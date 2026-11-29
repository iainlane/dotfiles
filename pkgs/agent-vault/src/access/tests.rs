use std::{fs, os::unix::fs::PermissionsExt, sync::Arc};

use ap_proxy::server::ProxyServer;
use assert_matches::assert_matches;
use clap::Parser;
use pretty_assertions::assert_eq;
use rstest::rstest;
use tempfile::tempdir;
use tokio::{net::TcpListener, task::JoinHandle};
use tracing::instrument::WithSubscriber;

use super::*;

#[rstest]
#[case::missing(Some("current"), None, (false, Some("current")))]
#[case::expired(Some("current"), Some("expired"), (false, Some("current")))]
#[case::current(Some("current"), Some("current"), (true, None))]
#[case::used(None, Some("current"), (false, None))]
#[case::disabled(None, None, (false, None))]
fn pairing_requires_the_current_one_time_token(
    #[case] outstanding: Option<&str>,
    #[case] psk_id: Option<&str>,
    #[case] expected: (bool, Option<&str>),
) {
    let mut gate = outstanding.map_or(PairingGate::Closed, |id| PairingGate::Psk(id.to_owned()));
    let admitted = Incoming::HandshakeInit {
        psk_id: psk_id.map(str::to_owned),
    }
    .permits(&mut gate);
    let remaining = match &gate {
        PairingGate::Psk(id) => Some(id.as_str()),
        PairingGate::Closed => None,
        PairingGate::Rendezvous => panic!("PSK pairing enabled rendezvous"),
    };
    assert_eq!((admitted, remaining), expected);
}

const TEST_ITEM_ID: &str = "89a837be-4607-4147-8d00-96f72cd8f279";

struct TestVault(Arc<Mutex<Option<String>>>);

impl Vault for TestVault {
    async fn lookup(&self, _query: &CredentialQuery) -> Result<Option<CredentialData>> {
        Ok(self.0.lock().await.clone().map(|password| CredentialData {
            username: None,
            password: Some(Zeroizing::new(password)),
            totp: None,
            uri: None,
            notes: None,
            credential_id: Some(TEST_ITEM_ID.into()),
            domain: None,
        }))
    }
}

#[rstest]
#[case::authorised(true, Some("synthetic audit password"), None, None)]
#[case::no_match(true, None, Some("no_accessible_item"), None)]
#[case::no_match_by_id(true, None, Some("no_accessible_item"), Some(TEST_ITEM_ID))]
#[case::unpaired(false, Some("synthetic audit password"), Some("unpaired_agent"), None)]
#[tokio::test]
async fn audits_read_decisions(
    #[case] paired: bool,
    #[case] password: Option<&str>,
    #[case] denial_reason: Option<&str>,
    #[case] requested_id: Option<&str>,
) -> Result<()> {
    const QUERY: &str = "synthetic private search text";
    let agent = IdentityKeyPair::generate().identity().fingerprint();
    let vault = TestVault(Arc::new(Mutex::new(password.map(str::to_owned))));
    let directory = tempdir()?;
    let path = directory.path().join("audit.jsonl");
    let subscriber = tracing_subscriber::fmt()
        .json()
        .with_writer(std::sync::Mutex::new(fs::File::create(&path)?))
        .finish();
    let (reply, response) = oneshot::channel();
    handle_request(
        &vault,
        paired.then_some(agent),
        UserClientRequest::CredentialRequest {
            query: requested_id.map_or_else(
                || CredentialQuery::Domain(QUERY.into()),
                |id| CredentialQuery::Id(id.into()),
            ),
            identity: agent,
            reply,
        },
    )
    .with_subscriber(subscriber)
    .await;

    let approved = denial_reason.is_none();
    let reply = response.await?;
    assert_eq!(
        (reply.approved, reply.credential_id.as_deref()),
        (approved, approved.then_some(TEST_ITEM_ID))
    );
    let log = fs::read_to_string(path)?;
    let fields = log
        .lines()
        .map(|line| {
            serde_json::from_str::<serde_json::Value>(line).map(|event| event["fields"].clone())
        })
        .collect::<serde_json::Result<Vec<_>>>()?;
    let mut expected = serde_json::json!({
        "message": "Credential request decided",
        "decision": if approved { "authorised" } else { "denied" },
        "agent_fingerprint": agent.to_hex(),
        "query_kind": if requested_id.is_some() { "id" } else { "domain" },
    });
    if let Some(reason) = denial_reason {
        expected["denial_reason"] = reason.into();
    } else {
        expected["credential_id"] = TEST_ITEM_ID.into();
    }
    if let Some(id) = requested_id {
        expected["requested_id"] = id.into();
    }
    assert_eq!(fields, [expected]);
    assert!(!log.contains(QUERY));
    assert!(!log.contains("synthetic audit password"));
    Ok(())
}

struct Task(JoinHandle<()>);

impl Drop for Task {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[rstest]
#[case::restart(false)]
#[case::partial_pairing(true)]
#[tokio::test]
async fn listener_restores_access_after_restart(#[case] reset_pairing: bool) -> Result<()> {
    let fixture = tempdir()?;
    let listener_path = fixture.path().join("listener");
    let agent_path = fixture.path().join("agent");
    let pairing_path = fixture.path().join("pairing-token");
    let bind = TcpListener::bind("127.0.0.1:0").await?;
    let address = bind.local_addr()?;
    let relay = format!("ws://{address}");
    let _relay_task = Task(tokio::spawn(async move {
        ProxyServer::new(address)
            .run_with_listener(bind)
            .await
            .expect("Run the test relay");
    }));
    let initiator = State::open(&agent_path)?.fingerprint();
    let listener = State::open(&listener_path)?.fingerprint();
    let secret = Arc::new(Mutex::new(Some("first".to_owned())));
    let start_listener = || -> Task {
        let secret = secret.clone();
        let relay = relay.clone();
        let pairing_path = pairing_path.clone();
        let listener_path = listener_path.clone();
        Task(tokio::spawn(async move {
            let state = State::open(&listener_path).expect("Open listener state");
            serve(
                &state,
                relay,
                initiator,
                &pairing_path,
                None,
                &TestVault(secret),
            )
            .await
            .expect("Run the test listener");
        }))
    };

    let first_listener = start_listener();
    let token = wait_for_pairing_token(&pairing_path).await?;

    let stranger = State::open(&fixture.path().join("stranger"))?;
    let stranger_client = Remote::connect(&stranger, relay.clone(), listener).await?;
    assert!(
        timeout(Duration::from_millis(250), stranger_client.pair(&token))
            .await
            .is_err()
    );
    drop(stranger_client);

    let agent_state = State::open(&agent_path)?;
    let agent = Remote::connect(&agent_state, relay.clone(), listener).await?;
    agent.pair(&token).await?;
    let query = CredentialQuery::Search("test item".into());
    let read_timeout = Duration::from_secs(2);
    let password = agent
        .read(&query, read_timeout)
        .await?
        .password
        .map(|value| value.to_string());
    assert_eq!(password, Some("first".to_string()));
    assert!(!pairing_path.exists());
    assert_matches!(
        State::reset_pairing(&listener_path),
        Err(crate::state::ResetError::Lock(_))
    );

    first_listener.0.abort();
    timeout(Duration::from_secs(2), async {
        while !first_listener.0.is_finished() {
            tokio::task::yield_now().await;
        }
    })
    .await
    .context("The first listener did not stop")?;
    drop(first_listener);
    drop(agent);
    drop(agent_state);

    if reset_pairing {
        fs::remove_file(agent_path.join("connection.json"))?;
        let args = crate::cli::Arguments::try_parse_from([
            "agent-vault".into(),
            "--state-directory".into(),
            listener_path.clone().into_os_string(),
            "reset-pairing".into(),
        ])?;
        assert_eq!(
            crate::app::run(args, std::io::sink(), false).await?,
            std::process::ExitCode::SUCCESS
        );
        assert_eq!(State::open(&listener_path)?.fingerprint(), listener);
    }

    *secret.lock().await = Some("second".to_string());
    let _second_listener = start_listener();
    let agent_state = State::open(&agent_path)?;
    let agent = Remote::connect(&agent_state, relay, listener).await?;
    if reset_pairing {
        let token = wait_for_pairing_token(&pairing_path).await?;
        agent.pair(&token).await?;
    }
    let password = timeout(Duration::from_secs(4), async {
        loop {
            if let Ok(result) = agent.read(&query, Duration::from_millis(250)).await {
                break result.password.map(|value| value.to_string());
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .context("The paired agent could not read after restart")?;
    assert_eq!(password, Some("second".to_string()));
    assert!(!pairing_path.exists());

    *secret.lock().await = None;
    assert!(agent.read(&query, read_timeout).await.is_err());
    Ok(())
}

#[tokio::test]
async fn listener_exits_when_token_pairing_cannot_be_saved() -> Result<()> {
    let fixture = tempdir()?;
    let listener_path = fixture.path().join("listener");
    let pairing_path = fixture.path().join("pairing-token");
    let agent_state = State::open(&fixture.path().join("agent"))?;
    let initiator = agent_state.fingerprint();
    let listener_state = State::open(&listener_path)?;
    let listener = listener_state.fingerprint();
    let bind = TcpListener::bind("127.0.0.1:0").await?;
    let address = bind.local_addr()?;
    let relay = format!("ws://{address}");
    let _relay_task = Task(tokio::spawn(async move {
        ProxyServer::new(address)
            .run_with_listener(bind)
            .await
            .expect("Run the test relay");
    }));
    let vault = TestVault(Arc::new(Mutex::new(Some("synthetic value".into()))));
    let service = serve(
        &listener_state,
        relay.clone(),
        initiator,
        &pairing_path,
        None,
        &vault,
    );
    let agent = async {
        let token = wait_for_pairing_token(&pairing_path).await?;
        fs::create_dir(listener_path.join("connection.json"))?;
        let remote = Remote::connect(&agent_state, relay, listener).await?;
        if remote.pair(&token).await.is_ok() {
            let query = CredentialQuery::Search("test item".into());
            assert!(
                remote
                    .read(&query, Duration::from_millis(250))
                    .await
                    .is_err()
            );
        }
        Ok::<_, anyhow::Error>(())
    };

    let (result, paired) = timeout(Duration::from_secs(5), async {
        tokio::join!(service, agent)
    })
    .await?;
    paired?;
    let error = result.expect_err("Failed pairing persistence should stop the listener");
    assert_eq!(
        (error.to_string(), pairing_path.exists()),
        (
            "The listener could not save the Agent Access connection".into(),
            false
        )
    );
    Ok(())
}

async fn wait_for_pairing_token(path: &Path) -> Result<String> {
    timeout(Duration::from_secs(5), async {
        loop {
            if let Ok(token) = fs::read_to_string(path) {
                break token;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .context("The listener did not publish a pairing token")
}

#[rstest]
#[case::matching_fingerprints(true)]
#[case::mismatched_listener_fingerprint(false)]
#[tokio::test]
async fn rendezvous_requires_fingerprint_confirmation(#[case] matches: bool) -> Result<()> {
    use crate::rendezvous::Operator;

    let directory = tempdir()?;
    fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o700))?;
    let listener_path = directory.path().join("listener");
    let agent_path = directory.path().join("agent");
    let pairing_path = directory.path().join("pairing-token");
    let socket = directory.path().join("rendezvous.sock");
    let bind = TcpListener::bind("127.0.0.1:0").await?;
    let address = bind.local_addr()?;
    let relay = format!("ws://{address}");
    let _relay_task = Task(tokio::spawn(async move {
        ProxyServer::new(address)
            .run_with_listener(bind)
            .await
            .expect("Run the test relay");
    }));
    let agent_state = State::open(&agent_path)?;
    let agent = agent_state.fingerprint();
    let listener = State::open(&listener_path)?.fingerprint();
    let mut service = tokio::spawn({
        let relay = relay.clone();
        let pairing_path = pairing_path.clone();
        let socket = socket.clone();
        let listener_path = listener_path.clone();
        async move {
            let state = State::open(&listener_path)?;
            let vault = TestVault(Arc::new(Mutex::new(Some("fresh secret".to_owned()))));
            serve(&state, relay, agent, &pairing_path, Some(&socket), &vault).await
        }
    });
    tokio::select! {
        result = &mut service => return result?,
        result = wait_for_pairing_token(&pairing_path) => { result?; }
    }

    let (mut operator, code) = Operator::connect(&socket).await?;
    let (send_agent, recv_agent) = oneshot::channel();
    let (send_listener, recv_listener) = oneshot::channel();
    let confirm_agent = async |fingerprint: &str| {
        send_agent
            .send(fingerprint.to_owned())
            .ok()
            .context("Send the agent's fingerprint to the operator")?;
        let other: String = recv_listener.await?;
        Ok(other == fingerprint)
    };
    let confirm_listener = async {
        let fingerprint = operator.fingerprint().await?;
        let reported = recv_agent.await?;
        assert_eq!(fingerprint, reported);
        assert!(!listener_path.join("connection.json").exists());
        assert!(!agent_path.join("connection.json").exists());

        let entered = if matches {
            reported
        } else {
            format!("{:06x}", u32::from_str_radix(&reported, 16)? ^ 1)
        };
        let result = operator.verify(&entered).await;
        send_listener
            .send(entered)
            .ok()
            .context("Send the listener's verification to the agent")?;
        Ok::<_, anyhow::Error>(result)
    };
    let (remote_result, operator_result) = timeout(Duration::from_secs(5), async {
        tokio::join!(
            Remote::pair_rendezvous(&agent_state, relay.clone(), None, code, confirm_agent),
            confirm_listener
        )
    })
    .await?;

    if matches {
        assert_eq!(remote_result?, listener);
        operator_result??;
        let remote = Remote::connect(&agent_state, relay, listener).await?;
        let credential = remote
            .read(
                &CredentialQuery::Search("test item".into()),
                Duration::from_secs(2),
            )
            .await?;
        assert_eq!(
            credential.password.map(|value| value.to_string()),
            Some("fresh secret".to_owned())
        );
        assert!(!socket.exists());
        assert!(!pairing_path.exists());
        service.abort();
    } else {
        assert!(remote_result.is_err());
        assert!(operator_result?.is_err());
        assert!(
            timeout(Duration::from_secs(2), &mut service)
                .await??
                .is_err()
        );
        assert!(!listener_path.join("connection.json").exists());
        assert!(!agent_path.join("connection.json").exists());
    }
    Ok(())
}
