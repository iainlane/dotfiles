use std::{fmt, path::Path, time::Duration};

use anyhow::{Context, Result};
use async_trait::async_trait;
use bitwarden_core::{DeviceType, auth::ClientManagedTokens};
use serde::Deserialize;
use tokio::{sync::Mutex, time::Instant};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::files::read_value;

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

impl ApiKeyTokens {
    pub(crate) fn new(identity_url: &str, directory: &Path, device: Uuid) -> Result<Self> {
        Ok(Self {
            http: reqwest::Client::builder()
                .https_only(!cfg!(debug_assertions))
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
    async fn request(&self) -> Result<AccessToken> {
        let device_type = (DeviceType::SDK as u8).to_string();
        let response = self
            .http
            .post(&self.endpoint)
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
            .context("Invalid Bitwarden access token lifetime")?;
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
        *token = self.request().await.ok();
        token.as_ref().map(|token| token.value.to_string())
    }
}
