use std::{
    ffi::OsString,
    io::{self, Write},
    path::Path,
    process::{Command as Process, ExitCode, ExitStatus, Stdio},
    time::Duration,
};

use anyhow::{Context, Result, bail};
use ap_client::CredentialQuery;
use ap_proxy_protocol::IdentityFingerprint;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    access::{self, Remote},
    cli::{Arguments, Command, Field, Read, RelayUrl},
    files::read_value,
    rendezvous::Operator,
    state::State,
    vault::{Bitwarden, SYNC_DEADLINE},
};

pub(crate) async fn run(args: Arguments, mut output: impl Write) -> Result<ExitCode> {
    match args.command {
        Command::Fingerprint => {
            let state = State::open(&args.state_directory)?;
            writeln!(output, "{}", state.fingerprint().to_hex())?;
        }
        Command::Serve {
            credentials_directory,
            pairing_file,
            rendezvous_socket,
        } => {
            let state = State::open(&args.state_directory)?;
            Box::pin(serve(
                &state,
                &credentials_directory,
                &pairing_file,
                rendezvous_socket.as_deref(),
            ))
            .await?;
        }
        Command::ResetPairing => {
            State::reset_pairing(&args.state_directory)?;
            tracing::info!("Cleared the Agent Access pairing");
        }
        Command::Rendezvous { socket } => {
            let (mut operator, code) = Operator::connect(&socket).await?;
            writeln!(output, "Rendezvous code {code} (expires in five minutes)")?;
            output.flush()?;
            let fingerprint = operator.fingerprint().await?;
            let entered = read_handshake_fingerprint(&mut output, &fingerprint)?;
            operator.verify(&entered).await?;
            writeln!(output, "Listener paired")?;
        }
        Command::Pair {
            relay,
            listener,
            pairing,
        } => {
            let state = State::open(&args.state_directory)?;
            match (pairing.token_file, pairing.rendezvous_code) {
                (Some(file), None) => {
                    let listener =
                        listener.context("Specify the listener fingerprint for token pairing")?;
                    let token = Zeroizing::new(read_value(&file)?);
                    Remote::connect(&state, relay.into(), listener)
                        .await?
                        .pair(&token)
                        .await?;
                }
                (None, Some(code)) => {
                    let listener = Remote::pair_rendezvous(
                        &state,
                        relay.into(),
                        listener,
                        code,
                        async |fingerprint| {
                            Ok(
                                fingerprint.eq_ignore_ascii_case(&read_handshake_fingerprint(
                                    &mut output,
                                    fingerprint,
                                )?),
                            )
                        },
                    )
                    .await?;
                    writeln!(
                        output,
                        "Agent pairing saved. Listener identity {}",
                        listener.to_hex()
                    )?;
                }
                _ => bail!("Specify one pairing method"),
            }
        }
        Command::Run(request) => return read(State::open(&args.state_directory)?, request).await,
    }
    Ok(ExitCode::SUCCESS)
}

fn read_handshake_fingerprint(output: &mut impl Write, fingerprint: &str) -> Result<String> {
    writeln!(output, "Local handshake fingerprint {fingerprint}")?;
    write!(output, "Enter the fingerprint shown on the other device: ")?;
    output.flush()?;
    let mut input = String::new();
    io::stdin().read_line(&mut input)?;
    Ok(input.trim().to_owned())
}

#[tracing::instrument(skip_all)]
async fn serve(
    state: &State,
    credentials: &Path,
    pairing_file: &Path,
    rendezvous_socket: Option<&Path>,
) -> Result<()> {
    let relay = read_value(&credentials.join("relay-url"))?.parse::<RelayUrl>()?;
    let fingerprint = read_value(&credentials.join("agent-fingerprint"))?;
    let agent =
        IdentityFingerprint::from_hex(&fingerprint).context("Read configured agent fingerprint")?;
    let device_id = Uuid::from_bytes(
        *state
            .fingerprint()
            .0
            .first_chunk()
            .context("Read listener identity")?,
    );
    let vault = Bitwarden::login(credentials, device_id, SYNC_DEADLINE).await?;
    access::serve(
        state,
        relay.into(),
        agent,
        pairing_file,
        rendezvous_socket,
        vault,
    )
    .await
}

#[tracing::instrument(skip_all)]
async fn read(state: State, request: Read) -> Result<ExitCode> {
    let query = match (request.item_id, request.item) {
        (Some(id), None) => CredentialQuery::Id(id.to_string()),
        (None, Some(name)) => CredentialQuery::Search(name),
        _ => bail!("Specify one item name or item ID"),
    };
    let remote = Remote::connect(&state, request.relay.into(), request.listener).await?;
    let credential = remote.read(&query, Duration::from_secs(45)).await?;
    let secret = match request.field {
        Field::Password => credential.password,
        Field::Username => credential.username.map(Zeroizing::new),
        Field::Notes => credential.notes.map(Zeroizing::new),
        Field::Totp => credential.totp.map(Zeroizing::new),
    }
    .context("The vault item did not provide the requested field")?;
    drop(remote);
    drop(state);

    let status = send_to_program(&request.program, secret)?;
    Ok(ExitCode::from(
        status
            .code()
            .and_then(|code| u8::try_from(code).ok())
            .unwrap_or(1),
    ))
}

fn send_to_program(program: &[OsString], secret: Zeroizing<String>) -> Result<ExitStatus> {
    let (executable, args) = program.split_first().context("Specify a command to run")?;
    let mut child = Process::new(executable)
        .args(args)
        .stdin(Stdio::piped())
        .spawn()
        .context("Start the credential consumer")?;
    let mut stdin = child.stdin.take().context("Open the credential pipe")?;
    let write = stdin.write_all(secret.as_bytes());
    drop(stdin);
    drop(secret);

    let status = child.wait().context("Wait for the credential consumer")?;
    if status.success() {
        write.context("Write the credential to the consumer's stdin")?;
    }
    Ok(status)
}

#[cfg(test)]
mod tests {
    use std::fs;

    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn passes_exact_secret_bytes_as_standard_input() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let received = directory.path().join("received");
        let command = [
            OsString::from("sh"),
            OsString::from("-c"),
            OsString::from("cat > \"$1\""),
            OsString::from("consumer"),
            received.clone().into_os_string(),
        ];

        let credential = "line 1\nline 2";
        let status = send_to_program(&command, Zeroizing::new(credential.to_owned()))?;

        assert_eq!(
            (status.code(), fs::read_to_string(received)?),
            (Some(0), credential.to_owned())
        );
        Ok(())
    }
}
