use std::{ffi::OsString, path::PathBuf, str::FromStr};

use ap_proxy_protocol::{IdentityFingerprint, RendezvousCode};
use clap::{Parser, Subcommand, ValueEnum};
use reqwest::Url;
use uuid::Uuid;

use crate::rendezvous;

#[derive(Parser)]
#[command(about = "Read credentials through Bitwarden Agent Access")]
pub(crate) struct Arguments {
    #[arg(long)]
    pub(crate) state_directory: PathBuf,
    #[command(subcommand)]
    pub(crate) command: Command,
}

#[derive(Subcommand)]
pub(crate) enum Command {
    /// Print the local identity fingerprint.
    Fingerprint,
    /// Serve requests from the authorised agent.
    Serve {
        #[arg(long)]
        credentials_directory: PathBuf,
        #[arg(long)]
        pairing_file: PathBuf,
        #[arg(long)]
        rendezvous_socket: Option<PathBuf>,
    },
    /// Clear a stopped listener's pairing and retain its identity.
    ResetPairing,
    /// Generate a short code and verify the agent on the listener.
    Rendezvous {
        #[arg(long, default_value = "/run/agent-vault/rendezvous.sock")]
        socket: PathBuf,
    },
    /// Pair with a listener using a one-time token or a short code.
    Pair {
        #[arg(long)]
        relay: RelayUrl,
        #[arg(long, value_parser = IdentityFingerprint::from_hex)]
        listener: Option<IdentityFingerprint>,
        #[command(flatten)]
        pairing: Pairing,
    },
    /// Read a field and pass it to a command on standard input.
    Run(Read),
}

#[derive(clap::Args)]
#[group(required = true, multiple = false)]
pub(crate) struct Pairing {
    #[arg(long, requires = "listener")]
    pub(crate) token_file: Option<PathBuf>,
    #[arg(long, value_parser = rendezvous::parse_code)]
    pub(crate) rendezvous_code: Option<RendezvousCode>,
}

#[derive(clap::Args)]
pub(crate) struct Read {
    #[arg(long)]
    pub(crate) relay: RelayUrl,
    #[arg(long, value_parser = IdentityFingerprint::from_hex)]
    pub(crate) listener: IdentityFingerprint,
    #[arg(long, conflicts_with = "item_id", required_unless_present = "item_id")]
    pub(crate) item: Option<String>,
    #[arg(long)]
    pub(crate) item_id: Option<Uuid>,
    #[arg(long, value_enum, default_value_t = Field::Password)]
    pub(crate) field: Field,
    #[arg(last = true, required = true, num_args = 1..)]
    pub(crate) program: Vec<OsString>,
}

#[derive(Clone, Copy, ValueEnum)]
pub(crate) enum Field {
    Password,
    Username,
    Notes,
    Totp,
}

#[derive(Clone)]
pub(crate) struct RelayUrl(Url);

#[derive(Debug, thiserror::Error)]
#[error("The Agent Access relay requires a valid wss:// URL")]
pub(crate) struct RelayUrlError;

impl FromStr for RelayUrl {
    type Err = RelayUrlError;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        let url = Url::parse(value).map_err(|_| RelayUrlError)?;
        if url.scheme() == "wss" && url.has_host() {
            return Ok(Self(url));
        }
        Err(RelayUrlError)
    }
}

impl From<RelayUrl> for String {
    fn from(value: RelayUrl) -> Self {
        Self::from(value.0)
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;
    use rstest::rstest;

    use super::*;

    #[rstest]
    #[case::short_code(&["--rendezvous-code", "abc-123-xyz"], None)]
    #[case::invalid_code(&["--rendezvous-code", "abc123xyz"], Some(clap::error::ErrorKind::ValueValidation))]
    #[case::token_without_listener(&["--token-file", "token"], Some(clap::error::ErrorKind::MissingRequiredArgument))]
    #[case::neither_method(&[], Some(clap::error::ErrorKind::MissingRequiredArgument))]
    fn pair_parses_one_pairing_method(
        #[case] method: &[&str],
        #[case] expected: Option<clap::error::ErrorKind>,
    ) {
        let args = [
            "agent-vault",
            "--state-directory",
            "state",
            "pair",
            "--relay",
            "wss://relay.example",
        ];
        let error = Arguments::try_parse_from(args.into_iter().chain(method.iter().copied()))
            .err()
            .map(|error| error.kind());
        assert_eq!(error, expected);
    }
}
