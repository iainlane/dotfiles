use std::{fmt, path::Path, time::Duration};

use anyhow::Result;
use async_trait::async_trait;
use bitwarden_api_base::new_http_client_builder;
use bitwarden_core::{DeviceType, auth::ClientManagedTokens};
use serde::Deserialize;
use tokio::{sync::Mutex, time::Instant};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::files::read_value;

// Bitwarden compares this version with its minimum for V2 account encryption.
pub(crate) const BITWARDEN_CLIENT_VERSION: &str = "2026.11.1";

pub(crate) struct ApiKeyTokens {
    http: reqwest::Client,
    endpoint: String,
    id: Zeroizing<String>,
    secret: Zeroizing<String>,
    device: String,
    token: Mutex<Option<AccessToken>>,
}

struct AccessToken {
    value: Zeroizing<String>,
    renew_at: Instant,
}

#[derive(Deserialize)]
struct TokenResponse {
    access_token: String,
    expires_in: u64,
}

#[derive(Debug, thiserror::Error)]
enum TokenError {
    #[error("OAuth server returned HTTP {0}")]
    HttpStatus(u16),
    #[error("OAuth request timed out")]
    Timeout,
    #[error("Could not connect to the OAuth server")]
    Connection,
    #[error("OAuth server returned an invalid token response")]
    InvalidResponse,
    #[error("Invalid Bitwarden access token lifetime")]
    InvalidLifetime,
    #[error("Could not complete the OAuth request")]
    Request,
}

impl From<reqwest::Error> for TokenError {
    fn from(error: reqwest::Error) -> Self {
        if let Some(status) = error.status() {
            return Self::HttpStatus(status.as_u16());
        }
        if error.is_timeout() {
            return Self::Timeout;
        }
        if error.is_connect() {
            return Self::Connection;
        }
        if error.is_decode() {
            return Self::InvalidResponse;
        }
        Self::Request
    }
}

impl ApiKeyTokens {
    pub(crate) fn new(identity_url: &str, directory: &Path, device: Uuid) -> Result<Self> {
        Ok(Self {
            http: new_http_client_builder()
                .redirect(reqwest::redirect::Policy::none())
                .timeout(Duration::from_secs(15))
                .build()?,
            endpoint: format!("{}/connect/token", identity_url.trim_end_matches('/')),
            id: Zeroizing::new(read_value(&directory.join("bitwarden-client-id"))?),
            secret: Zeroizing::new(read_value(&directory.join("bitwarden-client-secret"))?),
            device: device.to_string(),
            token: Mutex::new(None),
        })
    }

    pub(crate) async fn invalidate(&self) {
        self.token.lock().await.take();
    }

    #[tracing::instrument(skip_all)]
    async fn request(&self) -> Result<AccessToken, TokenError> {
        let device_type = (DeviceType::SDK as u8).to_string();
        let response = self
            .http
            .post(&self.endpoint)
            .header("Bitwarden-Client-Version", BITWARDEN_CLIENT_VERSION)
            .form(&[
                ("grant_type", "client_credentials"),
                ("scope", "api"),
                ("client_id", self.id.as_str()),
                ("client_secret", self.secret.as_str()),
                ("deviceIdentifier", self.device.as_str()),
                ("deviceType", device_type.as_str()),
                ("deviceName", "agent-vault"),
            ])
            .send()
            .await?
            .error_for_status()?
            .json::<TokenResponse>()
            .await?;
        let value = Zeroizing::new(response.access_token);
        let lifetime = response.expires_in;
        let renew_in = lifetime - 30.min(lifetime / 2);
        let renew_at = Instant::now()
            .checked_add(Duration::from_secs(renew_in))
            .ok_or(TokenError::InvalidLifetime)?;
        Ok(AccessToken { value, renew_at })
    }
}

impl fmt::Debug for ApiKeyTokens {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ApiKeyTokens")
            .finish_non_exhaustive()
    }
}

#[async_trait]
impl ClientManagedTokens for ApiKeyTokens {
    async fn get_access_token(&self) -> Option<String> {
        let mut token = self.token.lock().await;
        if let Some(cached) = &*token
            && Instant::now() < cached.renew_at
        {
            return Some(cached.value.to_string());
        }
        *token = match self.request().await {
            Ok(value) => Some(value),
            Err(error) => {
                tracing::warn!(%error, "Bitwarden OAuth request failed");
                None
            }
        };
        token.as_ref().map(|token| token.value.to_string())
    }
}
