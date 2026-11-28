use std::{fs, path::Path, sync::Arc, time::Duration};

use anyhow::{Context, Result, ensure};
use ap_client::{
    ClientError, CredentialData, CredentialQuery, CredentialRequestReply, DefaultProxyClient,
    FingerprintVerificationReply, MemoryIdentityProvider, ProxyClient, PskToken, RemoteClient,
    RemoteClientHandle, UserClient, UserClientNotification, UserClientRequest,
};
use ap_proxy_client::IncomingMessage;
use ap_proxy_protocol::{IdentityFingerprint, IdentityKeyPair, RendezvousCode};
use async_trait::async_trait;
use serde::Deserialize;
use tokio::{
    sync::{Mutex, mpsc, oneshot},
    time::timeout,
};
use zeroize::Zeroizing;

use crate::{
    state::{State, write_private},
    telemetry,
};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const VAULT_TIMEOUT: Duration = Duration::from_secs(30);

pub(crate) trait Vault {
    async fn lookup(&self, query: &CredentialQuery) -> Result<Option<CredentialData>>;
}

#[tracing::instrument(skip_all)]
pub(crate) async fn serve(
    state: &State,
    relay: String,
    agent: IdentityFingerprint,
    pairing_file: &Path,
    vault: impl Vault,
) -> Result<()> {
    remove_pairing_file(pairing_file)?;
    let connection = state.connections(agent)?;
    let needs_pairing = !connection.has_connection();
    let gate = Arc::new(Mutex::new(None));
    let proxy = PairedProxy {
        inner: DefaultProxyClient::from_url(relay),
        agent,
        gate: gate.clone(),
    };
    let mut handle = timeout(
        CONNECT_TIMEOUT,
        UserClient::connect(
            Box::new(MemoryIdentityProvider::from_keypair(state.identity())),
            Box::new(connection),
            Box::new(proxy),
            None,
            None,
        ),
    )
    .await
    .context("Timed out connecting to the Agent Access relay")??;

    if needs_pairing {
        let token = Zeroizing::new(handle.client.get_psk_token(None, false).await?);
        *gate.lock().await = Some(PskToken::parse(&token)?.psk().id());
        write_private(pairing_file, token.as_bytes())
            .context("Write the one-time pairing token")?;
        tracing::info!("Waiting for the configured agent to pair");
    } else {
        tracing::info!("Listening for the paired agent");
    }

    loop {
        tokio::select! {
            request = handle.requests.recv() => {
                handle_request(&vault, agent, request.context("Agent Access request channel closed")?).await;
            }
            notification = handle.notifications.recv() => {
                if let UserClientNotification::HandshakeFingerprint { identity, .. } =
                    notification.context("Agent Access notification channel closed")?
                    && identity == agent
                {
                    remove_pairing_file(pairing_file)?;
                    tracing::info!("Agent paired");
                }
            }
        }
    }
}

#[tracing::instrument(parent = None, skip_all, fields(trace_id = tracing::field::Empty))]
async fn handle_request(
    vault: &impl Vault,
    agent: IdentityFingerprint,
    request: UserClientRequest,
) {
    telemetry::record_trace_id();
    match request {
        UserClientRequest::VerifyFingerprint { reply, .. } => {
            let _ = reply.send(FingerprintVerificationReply {
                approved: false,
                name: None,
            });
        }
        UserClientRequest::CredentialRequest {
            query,
            identity,
            reply,
        } => {
            let credential = if identity == agent {
                match timeout(VAULT_TIMEOUT, vault.lookup(&query)).await {
                    Ok(Ok(result)) => result,
                    Ok(Err(error)) => {
                        tracing::warn!(%error, "Vault lookup failed");
                        None
                    }
                    Err(_) => {
                        tracing::warn!("Vault lookup timed out");
                        None
                    }
                }
            } else {
                None
            };
            let credential_id = credential
                .as_ref()
                .and_then(|item| item.credential_id.clone());
            let _ = reply.send(CredentialRequestReply {
                approved: credential.is_some(),
                credential,
                credential_id,
            });
        }
    }
}

fn remove_pairing_file(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error).context("Remove the pairing token file"),
    }
}

struct PairedProxy {
    inner: DefaultProxyClient,
    agent: IdentityFingerprint,
    gate: Arc<Mutex<Option<String>>>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "kebab-case")]
enum Incoming {
    HandshakeInit { psk_id: Option<String> },
    CredentialRequest,
}

impl Incoming {
    fn permits(self, gate: &mut Option<String>) -> bool {
        match self {
            Self::CredentialRequest => true,
            Self::HandshakeInit { psk_id } => {
                // The SDK accepts a cached peer's handshake without a PSK.
                // Pairing must prove possession of the one-time token before
                // replacing keys.
                if psk_id.is_some() && psk_id == *gate {
                    gate.take();
                    return true;
                }
                false
            }
        }
    }
}

#[async_trait]
impl ProxyClient for PairedProxy {
    async fn connect(
        &mut self,
        identity: IdentityKeyPair,
    ) -> Result<mpsc::UnboundedReceiver<IncomingMessage>, ClientError> {
        let listener = identity.identity().fingerprint();
        let mut incoming = self.inner.connect(identity).await?;
        let (send, receive) = mpsc::unbounded_channel();
        let (confirm, registered) = oneshot::channel();
        let agent = self.agent;
        let gate = self.gate.clone();
        tokio::spawn(async move {
            let mut confirm = Some(confirm);
            loop {
                let message = tokio::select! {
                    () = send.closed() => break,
                    message = incoming.recv() => message,
                };
                let Some(message) = message else {
                    break;
                };
                let IncomingMessage::Send {
                    source, payload, ..
                } = &message
                else {
                    continue;
                };
                if *source == listener && payload.is_empty() {
                    if let Some(confirm) = confirm.take() {
                        let _ = confirm.send(());
                    }
                    continue;
                }
                if *source == agent
                    && let Ok(kind) = serde_json::from_slice::<Incoming>(payload)
                    && kind.permits(&mut *gate.lock().await)
                    && send.send(message).is_err()
                {
                    break;
                }
            }
        });
        // The SDK returns as soon as it queues authentication. An echo proves
        // the relay can route to this connection before we publish a token.
        self.inner.send_to(listener, Vec::new()).await?;
        timeout(CONNECT_TIMEOUT, registered)
            .await
            .map_err(|_| ClientError::Timeout("Confirming listener registration".into()))?
            .map_err(|_| ClientError::ChannelClosed)?;
        Ok(receive)
    }

    async fn request_rendezvous(&self) -> Result<(), ClientError> {
        self.inner.request_rendezvous().await
    }

    async fn request_identity(&self, code: RendezvousCode) -> Result<(), ClientError> {
        self.inner.request_identity(code).await
    }

    async fn send_to(
        &self,
        fingerprint: IdentityFingerprint,
        data: Vec<u8>,
    ) -> Result<(), ClientError> {
        self.inner.send_to(fingerprint, data).await
    }

    async fn disconnect(&mut self) -> Result<(), ClientError> {
        self.inner.disconnect().await
    }
}

pub(crate) struct Remote {
    handle: RemoteClientHandle,
    listener: IdentityFingerprint,
}

impl Remote {
    #[tracing::instrument(skip_all)]
    pub(crate) async fn connect(
        state: &State,
        relay: String,
        listener: IdentityFingerprint,
    ) -> Result<Self> {
        let handle = timeout(
            CONNECT_TIMEOUT,
            RemoteClient::connect(
                Box::new(MemoryIdentityProvider::from_keypair(state.identity())),
                Box::new(state.connections(listener)?),
                Box::new(DefaultProxyClient::from_url(relay)),
            ),
        )
        .await
        .context("Timed out connecting to the Agent Access relay")??;

        Ok(Self { handle, listener })
    }

    #[tracing::instrument(skip_all)]
    pub(crate) async fn pair(&self, token: &str) -> Result<()> {
        let (key, listener) = PskToken::parse(token)?.into_parts();
        ensure!(
            listener == self.listener,
            "The pairing token is for a different listener"
        );
        timeout(
            CONNECT_TIMEOUT,
            self.handle.client.pair_with_psk(key, listener),
        )
        .await
        .context("Pairing timed out")??;
        Ok(())
    }

    #[tracing::instrument(skip_all)]
    pub(crate) async fn read(
        &self,
        query: &CredentialQuery,
        deadline: Duration,
    ) -> Result<CredentialData> {
        self.handle
            .client
            .load_cached_connection(self.listener)
            .await
            .context("Load the paired Agent Access connection")?;
        Ok(self
            .handle
            .client
            .request_credential(query, Some(deadline))
            .await?)
    }
}

#[cfg(test)]
mod tests;
