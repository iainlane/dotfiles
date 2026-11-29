//! Headless access to a dedicated Bitwarden vault through Agent Access.

mod access;
mod app;
mod cli;
mod files;
mod oauth;
mod rendezvous;
mod state;
mod telemetry;
mod vault;

use std::{io, process::ExitCode};

use clap::Parser;

use crate::cli::Arguments;

#[tokio::main]
async fn main() -> anyhow::Result<ExitCode> {
    let args = Arguments::parse();
    let _tracer = telemetry::init()?;
    match app::run(args, io::stdout()).await {
        Ok(status) => Ok(status),
        Err(error) => {
            tracing::error!(error = %format_args!("{error:#}"), "Agent Vault command failed");
            Ok(ExitCode::FAILURE)
        }
    }
}
