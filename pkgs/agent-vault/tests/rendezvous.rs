//! Checks for the operator's rendezvous command.

use std::{process::Stdio, time::Duration};

use anyhow::{Context, Result};
use pretty_assertions::assert_eq;
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixListener,
    process::Command,
    time::timeout,
};

#[tokio::test]
async fn exits_when_confirmation_expires_with_stdin_still_open() -> Result<()> {
    let directory = tempdir()?;
    let socket = directory.path().join("rendezvous.sock");
    let listener = UnixListener::bind(&socket)?;
    let mut cli = Command::new(env!("CARGO_BIN_EXE_agent-vault"))
        .arg("--state-directory")
        .arg(directory.path())
        .arg("rendezvous")
        .arg("--socket")
        .arg(socket)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()?;
    let _stdin = cli.stdin.take().context("Keep the CLI input open")?;
    let mut output = BufReader::new(cli.stdout.take().context("Read CLI output")?).lines();

    timeout(Duration::from_secs(5), async {
        let (mut service, _) = listener.accept().await?;
        service.write_all(b"ABC-DEF-123\na4c21e\n").await?;
        let observed = [output.next_line().await?, output.next_line().await?];
        assert_eq!(
            observed,
            [
                Some("Rendezvous code ABC-DEF-123 (expires in five minutes)".to_owned()),
                Some("Local handshake fingerprint a4c21e".to_owned()),
            ]
        );
        service.write_all(b"T").await?;
        drop(service);

        let result = cli.wait_with_output().await?;
        assert_eq!(result.status.code(), Some(1));
        let diagnostic = String::from_utf8(result.stderr)?;
        assert!(
            diagnostic.contains("Fingerprint confirmation expired. Request a new rendezvous code"),
            "{diagnostic}"
        );
        Ok::<_, anyhow::Error>(())
    })
    .await
    .context("The CLI kept waiting for input after the listener ended the pairing")??;
    Ok(())
}
