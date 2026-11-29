use std::{path::Path, sync::Arc, time::Duration};

use anyhow::{Context, Result, ensure};
use ap_client::{CredentialData, CredentialQuery};
use async_trait::async_trait;
use bitwarden_api_api::models::SyncResponseModel;
use bitwarden_api_base::ApiError;
use bitwarden_core::{
    Client, ClientSettings, OrganizationId, TimeoutSettings, TransportSettings, UserId,
    auth::ClientManagedTokenHandler,
    key_management::{
        MasterPasswordUnlockData,
        account_cryptographic_state::WrappedAccountCryptographicState,
        crypto::{InitOrgCryptoRequest, InitUserCryptoMethod, InitUserCryptoRequest},
        state_bridge::test_support::InMemoryStateBridge,
    },
};
use bitwarden_crypto_sync_handler::CryptoSyncHandler;
use bitwarden_pm::PasswordManagerClient;
use bitwarden_sync::{SyncClient, SyncError, SyncHandler, SyncHandlerError, SyncRequest};
use bitwarden_vault::{Cipher, CipherView, generate_totp};
use tokio::{sync::Mutex, time::timeout};
use uuid::Uuid;
use zeroize::Zeroizing;

use self::search::Selection;
use crate::{
    access::Vault,
    files::read_value,
    oauth::{ApiKeyTokens, BITWARDEN_CLIENT_VERSION},
};

mod search;

#[cfg(test)]
mod tests;

pub(crate) const SYNC_DEADLINE: Duration = Duration::from_secs(25);

#[derive(Debug, thiserror::Error)]
enum RefreshError {
    #[error("Bitwarden vault sync timed out")]
    DeadlineElapsed,
    #[error("Bitwarden vault sync failed")]
    SyncFailed,
    #[error("Bitwarden vault sync returned HTTP {0}")]
    HttpStatus(u16),
    #[error("Bitwarden vault sync returned an invalid response")]
    InvalidResponse,
    #[error("Bitwarden sync returned no snapshot")]
    MissingSnapshot,
}

#[derive(Debug, thiserror::Error)]
#[error("More than one vault item matched")]
struct AmbiguousItem;

pub(crate) struct Bitwarden {
    client: PasswordManagerClient,
    sync: SyncClient,
    latest: Arc<Snapshot>,
    tokens: Arc<ApiKeyTokens>,
    sync_deadline: Duration,
}

impl Bitwarden {
    #[tracing::instrument(skip_all)]
    pub(crate) async fn login(
        directory: &Path,
        device: Uuid,
        sync_deadline: Duration,
    ) -> Result<Self> {
        let settings = ClientSettings {
            identity_url: read_value(&directory.join("bitwarden-identity-url"))?,
            api_url: read_value(&directory.join("bitwarden-api-url"))?,
            device_identifier: Some(device.to_string()),
            bitwarden_client_version: Some(BITWARDEN_CLIENT_VERSION.into()),
            transport: Some(TransportSettings {
                timeouts: Some(TimeoutSettings {
                    request_ms: Some(15_000),
                    ..TimeoutSettings::default()
                }),
                ..TransportSettings::default()
            }),
            ..ClientSettings::default()
        };
        let tokens = Arc::new(ApiKeyTokens::new(
            &settings.identity_url,
            directory,
            device,
        )?);
        let client = PasswordManagerClient(Client::new_with_token_handler(
            Some(settings),
            ClientManagedTokenHandler::new(tokens.clone()),
        ));
        client
            .0
            .km_state_bridge()
            .register_bridge(Box::new(InMemoryStateBridge::default()));
        let latest = Arc::new(Snapshot::default());
        let sync = client.sync();
        sync.register_sync_handler(latest.clone());
        let vault = Self {
            client,
            sync,
            latest,
            tokens,
            sync_deadline,
        };
        let response = vault
            .refresh()
            .await
            .context("Download Bitwarden account keys")?;
        let password = Zeroizing::new(read_value(&directory.join("bitwarden-master-passphrase"))?);
        vault.unlock(&response, &password).await?;
        vault
            .sync
            .register_sync_handler(Arc::new(CryptoSyncHandler::new(vault.client.0.clone())));
        tracing::debug!("Unlocked the Bitwarden vault");
        Ok(vault)
    }

    #[tracing::instrument(skip_all)]
    async fn refresh(&self) -> Result<SyncResponseModel, RefreshError> {
        let request = SyncRequest {
            force: true,
            exclude_subdomains: Some(true),
        };
        self.latest.response.lock().await.take();
        let error = match timeout(self.sync_deadline, self.sync.sync(request)).await {
            Ok(Ok(_)) => {
                return self
                    .latest
                    .response
                    .lock()
                    .await
                    .take()
                    .ok_or(RefreshError::MissingSnapshot);
            }
            Ok(Err(SyncError::Api(ApiError::Response(response)))) => {
                RefreshError::HttpStatus(response.status.as_u16())
            }
            Ok(Err(SyncError::Api(ApiError::Serde(_)))) => RefreshError::InvalidResponse,
            Ok(Err(_)) => RefreshError::SyncFailed,
            Err(_) => RefreshError::DeadlineElapsed,
        };
        self.tokens.invalidate().await;
        Err(error)
    }

    async fn unlock(&self, response: &SyncResponseModel, password: &str) -> Result<()> {
        let profile = response
            .profile
            .as_deref()
            .context("Sync response has no account profile")?;
        let unlock_model = response
            .user_decryption
            .as_deref()
            .and_then(|options| options.master_password_unlock.as_deref())
            .context("Bitwarden did not provide master password unlock data")?;
        let master_password_unlock = MasterPasswordUnlockData::try_from(unlock_model)
            .ok()
            .context("Invalid Bitwarden master password unlock data")?;
        let account_cryptographic_state = if let Some(keys) = profile.account_keys.as_deref() {
            WrappedAccountCryptographicState::try_from(keys)
                .ok()
                .context("Invalid Bitwarden account keys")?
        } else {
            let private_key = profile
                .private_key
                .as_ref()
                .context("Sync response has no account keys")?
                .parse()
                .ok()
                .context("Invalid Bitwarden private key")?;
            WrappedAccountCryptographicState::V1 { private_key }
        };
        let user_id = profile
            .id
            .map(UserId::new)
            .context("Sync response has no account ID")?;
        let email = profile
            .email
            .clone()
            .context("Sync response has no account email")?;

        self.client
            .crypto()
            .initialize_user_crypto(InitUserCryptoRequest {
                user_id: Some(user_id),
                email,
                kdf_params: master_password_unlock.kdf.clone(),
                account_cryptographic_state,
                method: InitUserCryptoMethod::MasterPasswordUnlock {
                    password: password.to_owned(),
                    master_password_unlock,
                },
                upgrade_token: None,
            })
            .await
            .ok()
            .context("Could not unlock the Bitwarden vault")?;
        ensure!(
            self.client.is_unlocked(),
            "Bitwarden login did not unlock the vault"
        );
        Ok(())
    }

    async fn initialize_organisations(&self, response: &SyncResponseModel) -> Result<()> {
        let organizations = response
            .profile
            .as_deref()
            .context("Sync response has no account profile")?
            .organizations
            .as_deref()
            .unwrap_or_default();
        let keys = organizations
            .iter()
            .filter_map(|organization| {
                Some((
                    OrganizationId::new(organization.id?),
                    organization.key.as_ref()?,
                ))
            })
            .map(|(id, key)| {
                Ok((
                    id,
                    key.parse()
                        .ok()
                        .context("Invalid Bitwarden organisation key")?,
                ))
            })
            .collect::<Result<_>>()?;

        self.client
            .crypto()
            .initialize_org_crypto(InitOrgCryptoRequest {
                organization_keys: keys,
            })
            .await
            .ok()
            .context("Could not unlock Bitwarden organisation items")?;
        Ok(())
    }
}

impl Vault for Bitwarden {
    #[tracing::instrument(skip_all)]
    async fn lookup(&self, query: &CredentialQuery) -> Result<Option<CredentialData>> {
        let Some(selection) = Selection::from_query(query)? else {
            return Ok(None);
        };
        let id = selection.id();
        let snapshot = self.refresh().await?;
        self.initialize_organisations(&snapshot).await?;
        let account_can_use_totp = snapshot.profile.as_ref().is_some_and(|profile| {
            profile.premium == Some(true) || profile.premium_from_organization == Some(true)
        });
        let ciphers = self.client.vault().ciphers();
        let items = snapshot
            .ciphers
            .context("Sync response has no items array")?;
        let mut matching = None;

        for raw in items {
            if raw.deleted_date.is_some()
                || id.is_some_and(|id| raw.id != Some(id))
                || (selection.ignores_archived() && raw.archived_date.is_some())
            {
                continue;
            }
            let cipher = Cipher::try_from(raw)
                .ok()
                .context("Bitwarden returned an invalid vault item")?;
            let view = ciphers
                .decrypt(cipher)
                .await
                .ok()
                .context("Could not decrypt a vault item")?;
            if !selection.matches(&view) {
                continue;
            }
            if matching.is_some() {
                return Err(AmbiguousItem.into());
            }
            matching = Some(view);
        }

        if matches!(query, CredentialQuery::Domain(_))
            && matching.as_ref().is_none_or(|view| view.login.is_none())
        {
            tracing::info!("No vault login matched the domain request");
            return Ok(None);
        }
        Ok(matching.and_then(|item| to_credential(item, account_can_use_totp)))
    }
}

#[derive(Default)]
struct Snapshot {
    response: Mutex<Option<SyncResponseModel>>,
}

#[async_trait]
impl SyncHandler for Snapshot {
    async fn on_sync(&self, response: &SyncResponseModel) -> Result<(), SyncHandlerError> {
        self.response.lock().await.replace(response.clone());
        Ok(())
    }
}

fn to_credential(view: CipherView, account_can_use_totp: bool) -> Option<CredentialData> {
    if view.partial || view.deleted_date.is_some() {
        return None;
    }
    let id = view.id?;
    let permitted = view.view_password;
    let (username, password, uri, totp) = match view.login {
        Some(login) => {
            let uri = login
                .uris
                .and_then(|uris| uris.into_iter().find_map(|entry| entry.uri));
            let totp = if permitted && (account_can_use_totp || view.organization_use_totp) {
                login.totp.filter(|seed| !seed.is_empty()).and_then(|seed| {
                    let Ok(response) = generate_totp(seed, None) else {
                        tracing::warn!("Could not generate a verification code for the vault item");
                        return None;
                    };
                    Some(response.code)
                })
            } else {
                None
            };
            (
                login.username,
                login.password.map(Zeroizing::new).filter(|_| permitted),
                uri,
                totp,
            )
        }
        None => (None, None, None, None),
    };
    let notes = view.notes;
    if username.is_none()
        && password.is_none()
        && notes.is_none()
        && totp.is_none()
        && uri.is_none()
    {
        return None;
    }
    Some(CredentialData {
        username,
        password,
        notes,
        totp,
        uri,
        credential_id: Some(id.to_string()),
        domain: None,
    })
}
