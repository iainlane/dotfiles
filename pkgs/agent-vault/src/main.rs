//! Headless access to a dedicated Bitwarden vault through Agent Access.

mod access;
mod app;
mod cli;
mod files;
mod oauth;
mod prompt;
mod rendezvous;
mod state;
mod telemetry;
mod vault;

use std::{
    io::{self, IsTerminal},
    process::ExitCode,
};

use clap::Parser;

use crate::cli::Arguments;

#[tokio::main]
async fn main() -> anyhow::Result<ExitCode> {
    let args = Arguments::parse();
    let _tracer = telemetry::init()?;
    let output = io::stdout();
    let interactive = output.is_terminal() && io::stdin().is_terminal();
    match app::run(args, output, interactive).await {
        Ok(status) => Ok(status),
        Err(error) => {
            tracing::error!(error = %format_args!("{error:#}"), "Agent Vault command failed");
            Ok(ExitCode::FAILURE)
        }
    }
}
