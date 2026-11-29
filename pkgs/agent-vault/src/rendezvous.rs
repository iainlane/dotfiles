use std::{
    fs,
    io::{self, ErrorKind},
    os::unix::fs::{FileTypeExt, PermissionsExt},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, anyhow, bail, ensure};
use ap_proxy_protocol::RendezvousCode;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{UnixListener, UnixStream},
    time::timeout,
};

pub(crate) const CODE_LIFETIME: Duration = Duration::from_mins(5);
pub(crate) const VERIFY_TIMEOUT: Duration = Duration::from_mins(1);

#[repr(u8)]
pub(crate) enum Confirmation {
    Saved = b'1',
    Expired = b'T',
    Rejected = b'N',
}

impl Confirmation {
    pub(crate) async fn send(self, stream: &mut UnixStream) -> io::Result<()> {
        stream.write_u8(self as u8).await
    }

    async fn receive(stream: &mut UnixStream) -> Result<()> {
        let mut response = [0];
        if stream.read(&mut response).await? == 0 {
            bail!("Ancaster ended the pairing. Request a new rendezvous code");
        }
        match response[0] {
            status if status == Self::Saved as u8 => Ok(()),
            status if status == Self::Expired as u8 => {
                bail!("Fingerprint confirmation expired. Request a new rendezvous code")
            }
            status if status == Self::Rejected as u8 => {
                bail!("The handshake fingerprints did not match. Request a new rendezvous code")
            }
            _ => bail!("Invalid pairing confirmation"),
        }
    }
}

pub(crate) fn parse_code(value: &str) -> Result<RendezvousCode, &'static str> {
    let is_code = value.len() == 11
        && value.split('-').all(|group| {
            group.len() == 3 && group.bytes().all(|byte| byte.is_ascii_alphanumeric())
        });
    if !is_code {
        return Err("Enter a rendezvous code in ABC-DEF-GHI format");
    }
    Ok(RendezvousCode::from_string(value.to_ascii_uppercase()))
}

pub(crate) struct Socket {
    listener: UnixListener,
    path: PathBuf,
}

impl Socket {
    pub(crate) fn prepare(path: &Path) -> Result<()> {
        let directory = path
            .parent()
            .context("Specify a rendezvous socket directory")?;
        #[expect(
            clippy::verbose_bit_mask,
            reason = "The octal mask shows which Unix permission bits must be clear"
        )]
        let private = directory.metadata()?.permissions().mode() & 0o077 == 0;
        ensure!(private, "The rendezvous socket directory must be private");
        Self::clear(path)
    }

    fn clear(path: &Path) -> Result<()> {
        let metadata = match path.symlink_metadata() {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error).context("Inspect the rendezvous socket path"),
        };
        ensure!(
            metadata.file_type().is_socket(),
            "The rendezvous path is in use"
        );
        fs::remove_file(path).context("Remove the rendezvous socket")
    }

    pub(crate) fn bind(path: &Path) -> Result<Self> {
        let listener = UnixListener::bind(path).context("Bind the rendezvous socket")?;
        Ok(Self {
            listener,
            path: path.to_path_buf(),
        })
    }

    pub(crate) async fn accept(socket: Option<&Self>) -> Result<UnixStream> {
        let Some(socket) = socket else {
            return std::future::pending().await;
        };
        let (stream, _) = socket
            .listener
            .accept()
            .await
            .context("Accept a rendezvous operator")?;
        Ok(stream)
    }
}

impl Drop for Socket {
    fn drop(&mut self) {
        let _ = Self::clear(&self.path);
    }
}

pub(crate) struct Operator(UnixStream);

impl Operator {
    pub(crate) async fn connect(path: &Path) -> Result<(Self, RendezvousCode)> {
        let mut stream = UnixStream::connect(path)
            .await
            .context("Connect to the unpaired listener's rendezvous socket")?;
        let code = timeout(crate::access::CONNECT_TIMEOUT, read_line::<11>(&mut stream))
            .await
            .context("Timed out waiting for the rendezvous code")??;
        Ok((Self(stream), parse_code(&code).map_err(anyhow::Error::msg)?))
    }

    pub(crate) async fn fingerprint(&mut self) -> Result<String> {
        timeout(CODE_LIFETIME, read_line::<6>(&mut self.0))
            .await
            .context("Timed out waiting for the agent to use the rendezvous code")?
            .context("Ancaster ended the rendezvous before the handshake")
    }

    pub(crate) async fn confirmation_ended(&mut self) -> anyhow::Error {
        match Confirmation::receive(&mut self.0).await {
            Ok(()) => anyhow!("Ancaster confirmed the pairing before receiving a fingerprint"),
            Err(error) => error,
        }
    }

    pub(crate) async fn verify(self, fingerprint: &str) -> Result<()> {
        let mut stream = self.0;
        ensure!(
            fingerprint.len() == 6 && fingerprint.bytes().all(|byte| byte.is_ascii_hexdigit()),
            "Enter the six-character fingerprint from the agent"
        );
        let sent = write_line(&mut stream, fingerprint).await;
        timeout(VERIFY_TIMEOUT, Confirmation::receive(&mut stream))
            .await
            .context("Timed out waiting for the listener to save the pairing")??;
        sent
    }
}

pub(crate) async fn read_line<const N: usize>(stream: &mut UnixStream) -> Result<String> {
    let mut value = [0; N];
    stream.read_exact(&mut value).await?;
    ensure!(
        stream.read_u8().await? == b'\n',
        "Invalid rendezvous response"
    );
    Ok(std::str::from_utf8(&value)?.to_owned())
}

pub(crate) async fn write_line(stream: &mut UnixStream, value: &str) -> Result<()> {
    stream.write_all(value.as_bytes()).await?;
    stream.write_u8(b'\n').await?;
    Ok(())
}
