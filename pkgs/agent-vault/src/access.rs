use std::{fs, path::Path, sync::Arc, time::Duration};

use anyhow::{Context, Result, ensure};
use ap_client::{
    ClientError, CredentialData, CredentialQuery, CredentialRequestReply, DefaultProxyClient,
    FingerprintVerificationReply, MemoryIdentityProvider, ProxyClient, PskToken, RemoteClient,
    RemoteClientFingerprintReply, RemoteClientHandle, RemoteClientRequest, UserClient,
    UserClientHandle, UserClientNotification, UserClientRequest,
};
use ap_proxy_client::IncomingMessage;
use ap_proxy_protocol::{IdentityFingerprint, IdentityKeyPair, RendezvousCode};
use async_trait::async_trait;
use serde::Deserialize;
use tokio::{
    io::AsyncReadExt,
    net::UnixStream,
    sync::{Mutex, mpsc, oneshot},
    time::timeout,
};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    rendezvous::{self, CODE_LIFETIME, Confirmation, Socket, VERIFY_TIMEOUT},
    state::{ConnectionFile, ConnectionStatus, State, write_private},
    telemetry,
};

pub(crate) const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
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
    rendezvous_socket: Option<&Path>,
    vault: &impl Vault,
) -> Result<()> {
    remove_pairing_file(pairing_file)?;
    if let Some(socket) = rendezvous_socket {
        ensure!(
            socket != pairing_file,
            "Use separate paths for the pairing token and rendezvous socket"
        );
        Socket::prepare(socket)?;
    }
    let mut connection = state.connections(agent)?;
    let needs_pairing = !connection.has_connection();
    let mut connection_status = connection.monitor_listener();
    let gate = Arc::new(Mutex::new(PairingGate::Closed));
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

    let mut operator = if needs_pairing {
        let socket = rendezvous_socket.map(Socket::bind).transpose()?;
        let token = Zeroizing::new(handle.client.get_psk_token(None, false).await?);
        *gate.lock().await = PairingGate::Psk(PskToken::parse(&token)?.psk().id());
        write_private(pairing_file, token.as_bytes())
            .context("Write the one-time pairing token")?;
        tracing::info!("Waiting for the configured agent to pair");
        socket
    } else {
        tracing::info!("Listening for the paired agent");
        None
    };

    loop {
        let operator_ack = tokio::select! {
            failed = async {
                connection_status.wait_for(|status| *status == ConnectionStatus::Failed).await.map(|_| ())
            } => {
                remove_pairing_file(pairing_file)?;
                failed.context("Agent Access connection store closed")?;
                anyhow::bail!("The listener could not save the Agent Access connection");
            }
            request = handle.requests.recv() => {
                let paired = (*connection_status.borrow() == ConnectionStatus::Saved).then_some(agent);
                handle_request(vault, paired, request.context("Agent Access request channel closed")?).await;
                continue;
            }
            notification = handle.notifications.recv() => {
                match notification.context("Agent Access notification channel closed")? {
                    UserClientNotification::HandshakeFingerprint { identity, .. } if identity == agent => None,
                    UserClientNotification::ClientDisconnected {} => {
                        tracing::warn!("Disconnected from the Agent Access relay");
                        continue;
                    }
                    UserClientNotification::Reconnected {} => {
                        tracing::info!("Reconnected to the Agent Access relay");
                        continue;
                    }
                    _ => continue,
                }
            }
            stream = Socket::accept(operator.as_ref()) => {
                let mut stream = stream?;
                if !gate.lock().await.disable_psk() {
                    continue;
                }
                remove_pairing_file(pairing_file)?;
                pair_listener(&mut handle, agent, &gate, &mut stream).await?;
                Some(stream)
            }
        };
        operator = None;
        remove_pairing_file(pairing_file)?;
        tracing::info!("Agent paired");
        if let Some(mut stream) = operator_ack {
            let _ = Confirmation::Saved.send(&mut stream).await;
        }
    }
}

#[tracing::instrument(skip_all)]
async fn pair_listener(
    handle: &mut UserClientHandle,
    agent: IdentityFingerprint,
    gate: &Mutex<PairingGate>,
    operator: &mut UnixStream,
) -> Result<()> {
    let code = timeout(CONNECT_TIMEOUT, handle.client.get_rendezvous_token(None))
        .await
        .context("Timed out requesting a rendezvous code")??;
    rendezvous::parse_code(code.as_str()).map_err(anyhow::Error::msg)?;
    *gate.lock().await = PairingGate::Rendezvous;
    rendezvous::write_line(operator, code.as_str()).await?;

    let verification = timeout(CODE_LIFETIME, async {
        loop {
            if let UserClientRequest::VerifyFingerprint {
                fingerprint,
                identity,
                reply,
            } = handle
                .requests
                .recv()
                .await
                .context("Agent Access request channel closed")?
                && identity == agent
            {
                return Ok::<_, anyhow::Error>((fingerprint, reply));
            }
        }
    });
    let (fingerprint, reply) = tokio::select! {
        result = verification => result.context("Rendezvous code expired before the agent paired")??,
        _ = operator.read_u8() => anyhow::bail!("The rendezvous operator left before the handshake"),
    };

    rendezvous::write_line(operator, &fingerprint).await?;
    let entered = match timeout(VERIFY_TIMEOUT, rendezvous::read_line::<6>(operator)).await {
        Ok(entered) => entered?,
        Err(error) => {
            let _ = Confirmation::Expired.send(operator).await;
            return Err(error).context("Timed out waiting for the agent's fingerprint");
        }
    };
    let approved = fingerprint.eq_ignore_ascii_case(&entered);
    ensure!(
        reply
            .send(FingerprintVerificationReply {
                approved,
                name: None
            })
            .is_ok(),
        "The listener stopped waiting for fingerprint verification"
    );
    if !approved {
        let _ = Confirmation::Rejected.send(operator).await;
        anyhow::bail!("The agent's handshake fingerprint did not match");
    }

    timeout(CONNECT_TIMEOUT, async {
        loop {
            match handle
                .notifications
                .recv()
                .await
                .context("Agent Access notification channel closed")?
            {
                UserClientNotification::FingerprintVerified {} => return Ok(()),
                UserClientNotification::Error { .. } => {
                    anyhow::bail!("The listener could not save the rendezvous pairing")
                }
                _ => (),
            }
        }
    })
    .await
    .context("Timed out waiting for the listener to save the rendezvous pairing")?
}

enum PairingGate {
    Closed,
    Psk(String),
    Rendezvous,
}

impl PairingGate {
    fn disable_psk(&mut self) -> bool {
        if !matches!(self, Self::Psk(_)) {
            return false;
        }
        *self = Self::Closed;
        true
    }
}

enum ReadDenial {
    UnpairedAgent,
    NoAccessibleItem,
    LookupFailed,
    LookupTimedOut,
}

impl ReadDenial {
    const fn as_str(&self) -> &'static str {
        match self {
            Self::UnpairedAgent => "unpaired_agent",
            Self::NoAccessibleItem => "no_accessible_item",
            Self::LookupFailed => "lookup_failed",
            Self::LookupTimedOut => "lookup_timed_out",
        }
    }
}

#[tracing::instrument(parent = None, skip_all, fields(trace_id = tracing::field::Empty))]
async fn handle_request(
    vault: &impl Vault,
    paired: Option<IdentityFingerprint>,
    request: UserClientRequest,
) {
    telemetry::record_trace_id();
    match request {
        UserClientRequest::VerifyFingerprint { reply, .. } => {
            tracing::warn!("Rejected fingerprint verification outside rendezvous pairing");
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
            let result = if paired == Some(identity) {
                match timeout(VAULT_TIMEOUT, vault.lookup(&query)).await {
                    Ok(Ok(credential)) => credential.ok_or(ReadDenial::NoAccessibleItem),
                    Ok(Err(error)) => {
                        tracing::warn!(%error, "Vault lookup failed");
                        Err(ReadDenial::LookupFailed)
                    }
                    Err(_) => Err(ReadDenial::LookupTimedOut),
                }
            } else {
                Err(ReadDenial::UnpairedAgent)
            };
            let (query_kind, requested_id) = match query {
                CredentialQuery::Domain(_) => ("domain", None),
                CredentialQuery::Id(id) => ("id", Uuid::parse_str(&id).ok()),
                CredentialQuery::Search(_) => ("search", None),
            };
            let approved = result.is_ok();
            let denial_reason = result.as_ref().err().map(ReadDenial::as_str);
            let credential = result.ok();
            let credential_id = credential
                .as_ref()
                .and_then(|item| item.credential_id.clone());
            let logged_id = credential_id
                .as_deref()
                .and_then(|id| Uuid::parse_str(id).ok());
            tracing::info!(
                decision = if approved { "authorised" } else { "denied" },
                agent_fingerprint = identity.to_hex(),
                query_kind,
                denial_reason,
                requested_id = requested_id.as_ref().map(tracing::field::display),
                credential_id = logged_id.as_ref().map(tracing::field::display),
                "Credential request decided"
            );
            if reply
                .send(CredentialRequestReply {
                    approved,
                    credential,
                    credential_id,
                })
                .is_err()
            {
                tracing::warn!("The Agent Access request closed before the listener could reply");
            }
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
    gate: Arc<Mutex<PairingGate>>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "kebab-case")]
enum Incoming {
    HandshakeInit { psk_id: Option<String> },
    CredentialRequest,
}

impl Incoming {
    fn permits(self, gate: &mut PairingGate) -> bool {
        match self {
            Self::CredentialRequest => true,
            Self::HandshakeInit { psk_id } => {
                // The SDK accepts a cached peer's handshake without a PSK.
                // Keep the gate closed once the listener has paired.
                if match (&*gate, psk_id) {
                    (PairingGate::Psk(expected), Some(id)) => *expected == id,
                    (PairingGate::Rendezvous, None) => true,
                    _ => false,
                } {
                    *gate = PairingGate::Closed;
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
                let forward = match &message {
                    IncomingMessage::RendezvousInfo(_) => true,
                    IncomingMessage::Send {
                        source, payload, ..
                    } if *source == listener && payload.is_empty() => {
                        if let Some(confirm) = confirm.take() {
                            let _ = confirm.send(());
                        }
                        false
                    }
                    IncomingMessage::Send {
                        source, payload, ..
                    } if *source == agent => match serde_json::from_slice::<Incoming>(payload) {
                        Ok(kind) => kind.permits(&mut *gate.lock().await),
                        Err(_) => false,
                    },
                    _ => false,
                };
                if forward && send.send(message).is_err() {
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
        let handle = Self::connect_with(state, relay, state.connections(listener)?).await?;
        Ok(Self { handle, listener })
    }

    async fn connect_with(
        state: &State,
        relay: String,
        connection: ConnectionFile,
    ) -> Result<RemoteClientHandle> {
        Ok(timeout(
            CONNECT_TIMEOUT,
            RemoteClient::connect(
                Box::new(MemoryIdentityProvider::from_keypair(state.identity())),
                Box::new(connection),
                Box::new(DefaultProxyClient::from_url(relay)),
            ),
        )
        .await
        .context("Timed out connecting to the Agent Access relay")??)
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
    pub(crate) async fn pair_rendezvous(
        state: &State,
        relay: String,
        listener: Option<IdentityFingerprint>,
        code: RendezvousCode,
        verify: impl AsyncFnOnce(&str) -> Result<bool>,
    ) -> Result<IdentityFingerprint> {
        let connection = match listener {
            Some(listener) => state.connections(listener)?,
            None => state.discover_connection(),
        };
        let mut handle = Self::connect_with(state, relay, connection).await?;
        let pair = handle.client.pair_with_handshake(code.to_string(), true);
        tokio::pin!(pair);
        let RemoteClientRequest::VerifyFingerprint { fingerprint, reply } = tokio::select! {
            result = &mut pair => {
                result?;
                anyhow::bail!("The remote client did not request fingerprint verification");
            }
            request = handle.requests.recv() => request.context("The remote client stopped before fingerprint verification")?,
        };
        let approved = tokio::select! {
            result = &mut pair => {
                result?;
                anyhow::bail!("The remote client stopped waiting for fingerprint verification");
            }
            result = verify(&fingerprint) => result?,
        };
        ensure!(
            reply
                .send(RemoteClientFingerprintReply { approved })
                .is_ok(),
            "The remote client stopped waiting for fingerprint verification"
        );
        ensure!(
            approved,
            "The listener's handshake fingerprint did not match"
        );
        Ok(pair.await?)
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
