use std::{
    fs::{self, DirBuilder, File, OpenOptions, TryLockError},
    io::{ErrorKind, Write},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use ap_client::{ClientError, ConnectionInfo, ConnectionStore, traits::ConnectionUpdate};
use ap_noise::{MultiDeviceTransport, PersistentTransportState};
use ap_proxy_protocol::{IdentityFingerprint, IdentityKeyPair};
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use tempfile::NamedTempFile;
use tokio::sync::watch;
use zeroize::Zeroizing;

const CONNECTION_FILE: &str = "connection.json";

#[derive(Debug, thiserror::Error)]
pub(crate) enum ResetError {
    #[error("Open the Agent Access state lock")]
    OpenLock(#[source] std::io::Error),
    #[error("Lock the Agent Access state directory before resetting pairing")]
    Lock(#[from] TryLockError),
    #[error("Remove the persisted Agent Access pairing")]
    RemovePairing(#[source] std::io::Error),
    #[error("Sync the Agent Access state directory")]
    SyncDirectory(#[source] std::io::Error),
}

pub(crate) struct State {
    directory: PathBuf,
    identity: IdentityKeyPair,
    _lock: File,
}

impl State {
    pub(crate) fn open(directory: &Path) -> Result<Self> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(directory)?;
        let metadata = fs::metadata(directory)?;
        #[expect(
            clippy::verbose_bit_mask,
            reason = "The octal mask shows which Unix permission bits must be clear"
        )]
        let private = metadata.permissions().mode() & 0o077 == 0;
        ensure!(
            metadata.is_dir() && private,
            "The state directory must be private: {}",
            directory.display()
        );
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .mode(0o600)
            .open(directory.join("lock"))?;
        lock.try_lock()
            .context("The Agent Access state directory is in use")?;

        let path = directory.join("identity.cose");
        let identity = match fs::read(&path) {
            Ok(bytes) => IdentityKeyPair::from_cose(&Zeroizing::new(bytes))
                .context("Read Agent Access identity")?,
            Err(error) if error.kind() == ErrorKind::NotFound => {
                let identity = IdentityKeyPair::generate();
                write_private(&path, &Zeroizing::new(identity.to_cose()))?;
                identity
            }
            Err(error) => return Err(error).context("Read Agent Access identity file"),
        };

        Ok(Self {
            directory: directory.to_path_buf(),
            identity,
            _lock: lock,
        })
    }

    pub(crate) fn identity(&self) -> IdentityKeyPair {
        self.identity.clone()
    }

    pub(crate) fn fingerprint(&self) -> IdentityFingerprint {
        self.identity.identity().fingerprint()
    }

    pub(crate) fn reset_pairing(directory: &Path) -> Result<(), ResetError> {
        // The reset runs as an administrator. Opening the existing lock avoids
        // creating a root-owned file before the dynamic service user starts.
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .open(directory.join("lock"))
            .map_err(ResetError::OpenLock)?;
        lock.try_lock()?;

        match fs::remove_file(directory.join(CONNECTION_FILE)) {
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(()),
            result => result.map_err(ResetError::RemovePairing)?,
        }
        File::open(directory)
            .and_then(|directory| directory.sync_all())
            .map_err(ResetError::SyncDirectory)
    }

    pub(crate) fn connections(&self, peer: IdentityFingerprint) -> Result<ConnectionFile> {
        let path = self.directory.join(CONNECTION_FILE);
        let connection = match fs::read(&path) {
            Ok(bytes) => {
                let record: Record = serde_json::from_slice(&Zeroizing::new(bytes))?;
                if record.peer == peer {
                    Some(record.decode()?)
                } else {
                    None
                }
            }
            Err(error) if error.kind() == ErrorKind::NotFound => None,
            Err(error) => return Err(error).context("Read Agent Access connection"),
        };
        Ok(ConnectionFile {
            path,
            peer: Some(peer),
            connection,
            listener_status: None,
        })
    }

    pub(crate) fn discover_connection(&self) -> ConnectionFile {
        ConnectionFile {
            path: self.directory.join(CONNECTION_FILE),
            peer: None,
            connection: None,
            listener_status: None,
        }
    }
}

pub(crate) fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let mut temporary = NamedTempFile::new_in(parent)?;
    temporary.write_all(bytes)?;
    temporary.as_file().sync_all()?;
    temporary.persist(path)?;
    File::open(parent)?.sync_all()?;
    Ok(())
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ConnectionStatus {
    Pending,
    Saved,
    Failed,
}

pub(crate) struct ConnectionFile {
    path: PathBuf,
    peer: Option<IdentityFingerprint>,
    connection: Option<ConnectionInfo>,
    listener_status: Option<watch::Sender<ConnectionStatus>>,
}

impl ConnectionFile {
    pub(crate) fn has_connection(&self) -> bool {
        self.connection.is_some()
    }

    pub(crate) fn monitor_listener(&mut self) -> watch::Receiver<ConnectionStatus> {
        let status = if self.has_connection() {
            ConnectionStatus::Saved
        } else {
            ConnectionStatus::Pending
        };
        let (send, receive) = watch::channel(status);
        self.listener_status = Some(send);
        receive
    }
}

#[derive(Serialize, Deserialize)]
struct Record {
    peer: IdentityFingerprint,
    cached_at: u64,
    last_connected_at: u64,
    transport: Vec<u8>,
}

impl Record {
    fn decode(self) -> Result<ConnectionInfo> {
        let transport = PersistentTransportState::from_bytes(&Zeroizing::new(self.transport))?;
        Ok(ConnectionInfo {
            fingerprint: self.peer,
            name: None,
            cached_at: self.cached_at,
            last_connected_at: self.last_connected_at,
            transport_state: Some(MultiDeviceTransport::from(transport)),
        })
    }

    fn encode(connection: &ConnectionInfo) -> Result<Self> {
        let transport = connection
            .transport_state
            .as_ref()
            .context("Missing transport state")?;
        Ok(Self {
            peer: connection.fingerprint,
            cached_at: connection.cached_at,
            last_connected_at: connection.last_connected_at,
            transport: PersistentTransportState::from(transport).to_bytes()?,
        })
    }
}

#[async_trait]
impl ConnectionStore for ConnectionFile {
    async fn get(&self, fingerprint: &IdentityFingerprint) -> Option<ConnectionInfo> {
        self.connection
            .as_ref()
            .filter(|item| item.fingerprint == *fingerprint)
            .cloned()
    }

    async fn save(&mut self, connection: ConnectionInfo) -> Result<(), ClientError> {
        if self.peer.is_some_and(|peer| peer != connection.fingerprint) {
            return Err(ClientError::ConnectionCache(
                "Unexpected peer identity".into(),
            ));
        }
        let persist = || -> Result<()> {
            let mut record = Record::encode(&connection)?;
            let serialized = serde_json::to_vec(&record);
            zeroize::Zeroize::zeroize(&mut record.transport);
            write_private(&self.path, &Zeroizing::new(serialized?))
        };
        let result = persist();
        if let Some(status) = &self.listener_status {
            let status_value = match &result {
                Ok(()) => ConnectionStatus::Saved,
                Err(error) => {
                    tracing::error!(%error, path = %self.path.display(), "Could not persist the Agent Access connection");
                    ConnectionStatus::Failed
                }
            };
            status.send_replace(status_value);
        }
        result.map_err(|error| ClientError::ConnectionCache(error.to_string()))?;
        self.peer = Some(connection.fingerprint);
        self.connection = Some(connection);
        Ok(())
    }

    async fn update(&mut self, update: ConnectionUpdate) -> Result<(), ClientError> {
        let mut connection = self
            .get(&update.fingerprint)
            .await
            .ok_or(ClientError::ConnectionNotFound)?;
        connection.last_connected_at = update.last_connected_at;
        self.save(connection).await
    }

    async fn list(&self) -> Vec<ConnectionInfo> {
        self.connection.iter().cloned().collect()
    }
}
