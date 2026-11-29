//! Startup checks for the Agent Vault executable.

use std::{fs, process::Command};

use anyhow::{Context, Result};
use pretty_assertions::assert_eq;
use serde::Deserialize;
use serde_json::json;
use tempfile::tempdir;
use wiremock::{
    Mock, MockServer, ResponseTemplate,
    matchers::{header, method, path},
};

#[derive(Deserialize)]
struct Diagnostic {
    fields: Failure,
}

#[derive(Debug, Deserialize, PartialEq)]
struct Failure {
    message: String,
    error: String,
}

#[tokio::test]
async fn a_fresh_listener_process_authenticates_before_sync() -> Result<()> {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/connect/token"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "access_token": "startup-fixture", "expires_in": 3600,
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/sync"))
        .and(header("Authorization", "Bearer startup-fixture"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&server)
        .await;

    let directory = tempdir()?;
    let credentials = directory.path().join("credentials");
    fs::create_dir(&credentials)?;
    for (file, value) in [
        ("bitwarden-identity-url", server.uri()),
        ("bitwarden-api-url", server.uri()),
        ("bitwarden-client-id", "user.synthetic".into()),
        ("bitwarden-client-secret", "synthetic secret".into()),
        ("bitwarden-master-passphrase", "synthetic passphrase".into()),
        ("agent-fingerprint", "a".repeat(64)),
        ("relay-url", "wss://relay.invalid".into()),
    ] {
        fs::write(credentials.join(file), value)?;
    }

    let state = directory.path().join("state");
    let token = directory.path().join("pairing-token");
    let output = tokio::task::spawn_blocking(move || {
        Command::new(env!("CARGO_BIN_EXE_agent-vault"))
            .arg("--state-directory")
            .arg(state)
            .arg("serve")
            .arg("--credentials-directory")
            .arg(credentials)
            .arg("--pairing-file")
            .arg(token)
            .output()
    })
    .await??;
    let diagnostic: Diagnostic = serde_json::from_slice(&output.stderr).with_context(|| {
        format!(
            "Read the startup diagnostic ({})\n{}",
            output.status,
            String::from_utf8_lossy(&output.stderr)
        )
    })?;

    assert_eq!(
        (output.status.code(), output.stdout, diagnostic.fields),
        (
            Some(1),
            Vec::new(),
            Failure {
                message: "Agent Vault command failed".into(),
                error: "Download Bitwarden account keys: Bitwarden vault sync failed".into(),
            }
        )
    );
    let requests = server
        .received_requests()
        .await
        .context("Read fixture requests")?;
    let observed = requests
        .iter()
        .map(|request| {
            (
                request.method.as_str(),
                request.url.path(),
                request
                    .headers
                    .get("authorization")
                    .and_then(|value| value.to_str().ok()),
            )
        })
        .collect::<Vec<_>>();
    assert_eq!(
        observed,
        [
            ("POST", "/connect/token", None),
            ("GET", "/sync", Some("Bearer startup-fixture")),
        ]
    );
    Ok(())
}
