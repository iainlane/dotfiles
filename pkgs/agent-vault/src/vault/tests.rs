use std::{
    fs,
    num::NonZeroU32,
    sync::atomic::{AtomicUsize, Ordering},
};

use assert_matches::assert_matches;
use bitwarden_core::key_management::{KeySlotIds, V2UpgradeToken};
use bitwarden_crypto::{
    Kdf, KeyEncryptable, KeyStore, MasterKey, PublicKey, SymmetricCryptoKey, SymmetricKeyAlgorithm,
    UnsignedSharedKey,
};
use bitwarden_vault::LoginView;
use pretty_assertions::assert_eq;
use rstest::rstest;
use serde::Deserialize;
use serde_json::{Value, json};
use tempfile::tempdir;
use wiremock::{
    Mock, MockServer, Request, ResponseTemplate,
    matchers::{header, method, path},
};

use super::*;

const EMAIL: &str = "fixture@example.com";
const PASSWORD: &str = "synthetic master password";
const USER: &str = "7045e926-f986-421c-8658-b5717edc9283";
const ITEM: &str = "Build API";
const ITEM_ID: &str = "a9d92711-d7ec-4173-a368-e55bc7425ba1";
const THIRD_ITEM_ID: &str = "8a32f41e-d7af-4958-9978-2b2603250728";
const OTHER_ORGANISATION: &str = "4235c402-63b4-44bc-b682-9d46e60dbe95";
const POLICY: &str = "bebf4e97-6e2f-46cc-961f-594c27a223f0";
const OTHER_ITEM_ID: &str = "3097f0b8-009c-4f65-8c45-5e3ca87614a5";
const ITEM_URI: &str = "https://www.build.example/login";
const ORGANISATION: &str = "d970c74d-18a9-41af-a53e-3f1052c30d97";

struct Account {
    profile: Value,
    unlock: Value,
    public_key: PublicKey,
    user_key: SymmetricCryptoKey,
}

#[tokio::test]
async fn startup_fails_when_the_initial_sync_stalls() -> Result<()> {
    let mock = MockServer::start().await;
    let dir = tempdir()?;
    write_credentials(dir.path(), &mock)?;
    Mock::given(method("POST"))
        .and(path("/connect/token"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "access_token": "startup-fixture", "expires_in": 3600,
        })))
        .mount(&mock)
        .await;
    Mock::given(method("GET"))
        .and(path("/sync"))
        .respond_with(ResponseTemplate::new(200).set_delay(std::time::Duration::from_secs(3)))
        .expect(1)
        .mount(&mock)
        .await;

    let result = tokio::time::timeout(
        std::time::Duration::from_secs(1),
        Bitwarden::login(dir.path(), Uuid::nil(), Duration::from_millis(250)),
    )
    .await?;
    let error = result.err().context("The stalled sync should fail")?;
    assert_matches!(
        error.downcast_ref::<RefreshError>(),
        Some(RefreshError::DeadlineElapsed)
    );
    Ok(())
}

#[tokio::test]
async fn reads_organisation_items_with_version_one_account_keys() -> Result<()> {
    verify_reads(version_one_account()?).await
}

fn version_one_account() -> Result<Account> {
    const ITERATIONS: u32 = 600_000;
    let kdf = Kdf::PBKDF2 {
        iterations: NonZeroU32::new(ITERATIONS).context("Fixture iterations")?,
    };
    let (user_key, wrapped_user_key) = MasterKey::derive(PASSWORD, EMAIL, &kdf)?.make_user_key()?;
    let pair = user_key.make_key_pair()?;
    let public_key = pair
        .public
        .to_string()
        .parse::<PublicKey>()
        .ok()
        .context("Read fixture RSA public key")?;
    Ok(Account {
        profile: json!({"id": USER, "email": EMAIL, "premium": true, "privateKey": pair.private.to_string()}),
        unlock: json!({"kdf": {"kdfType": 0, "iterations": ITERATIONS}, "salt": EMAIL,
            "masterKeyEncryptedUserKey": wrapped_user_key.to_string()}),
        public_key,
        user_key: user_key.0,
    })
}

#[tokio::test]
async fn reads_organisation_items_with_version_two_account_keys() -> Result<()> {
    verify_reads(version_two_account()?).await
}

fn version_two_account() -> Result<Account> {
    let client = Client::new(None);
    client
        .km_state_bridge()
        .register_bridge(Box::new(InMemoryStateBridge::default()));
    let registration = client
        .crypto()
        .make_user_password_registration(PASSWORD.into(), EMAIL.into())?;
    let keys = registration.account_keys_request;
    let public_key = keys
        .public_key_encryption_key_pair
        .as_ref()
        .and_then(|pair| pair.public_key.as_ref())
        .and_then(|key| key.parse::<PublicKey>().ok())
        .context("Read fixture RSA public key")?;
    let unlock = registration.master_password_unlock_data;
    let Kdf::Argon2id {
        iterations,
        memory,
        parallelism,
    } = unlock.kdf
    else {
        anyhow::bail!("Expected Argon2id for the version two fixture");
    };
    Ok(Account {
        profile: json!({"id": USER, "email": EMAIL, "premiumFromOrganization": true, "accountKeys": {
            "publicKeyEncryptionKeyPair": keys.public_key_encryption_key_pair,
            "signatureKeyPair": keys.signature_key_pair, "securityState": keys.security_state,
        }}),
        unlock: json!({"kdf": {"kdfType": 1, "iterations": iterations.get(),
            "memory": memory.get(), "parallelism": parallelism.get()}, "salt": EMAIL,
            "masterKeyEncryptedUserKey": unlock.master_key_wrapped_user_key.to_string(),
            "containedKeyId": unlock.contained_key_id.map(|id| id.to_string())}),
        public_key,
        user_key: registration.user_key,
    })
}

async fn verify_reads(account: Account) -> Result<()> {
    let organisation_key = SymmetricCryptoKey::make(SymmetricKeyAlgorithm::Aes256CbcHmac);
    #[expect(deprecated, reason = "The fixture uses a legacy RSA organisation key")]
    let organisation_key_wrapped =
        UnsignedSharedKey::encapsulate_key_unsigned(&organisation_key, &account.public_key)?;

    let mock = MockServer::start().await;
    let dir = tempdir()?;
    write_credentials(dir.path(), &mock)?;

    let auth_calls = AtomicUsize::new(0);
    let auth_reply = move |_: &Request| {
        let response = if auth_calls.fetch_add(1, Ordering::Relaxed) == 0 {
            json!({"access_token": "initial-fixture", "expires_in": 0})
        } else {
            json!({"access_token": "renewed-fixture", "expires_in": 3600})
        };
        ResponseTemplate::new(200).set_body_json(response)
    };
    Mock::given(method("POST"))
        .and(path("/connect/token"))
        .respond_with(auth_reply)
        .expect(2)
        .mount(&mock)
        .await;

    let mut profile = account.profile;
    profile["organizations"] =
        json!([{"id": ORGANISATION, "key": organisation_key_wrapped.to_string()}]);
    Mock::given(method("GET")).and(path("/sync")).and(header("Authorization", "Bearer initial-fixture"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "profile": profile, "userDecryption": {"masterPasswordUnlock": account.unlock}, "ciphers": [],
        }))).expect(1).mount(&mock).await;

    let encrypt = |value: &str| {
        value
            .encrypt_with_key(&organisation_key)
            .map(|value| value.to_string())
    };
    let mut login: LoginView = serde_json::from_value(json!({"uris": [{"uri": ITEM_URI}]}))?;
    login.generate_checksums();
    let checksum = login
        .uris
        .as_deref()
        .and_then(|uris| uris.first())
        .and_then(|uri| uri.uri_checksum.as_deref())
        .context("Generate the fixture URI checksum")?;
    let make_response = |login| -> Result<_> {
        let items = if let Some((password, seed, organisation_use_totp)) = login {
            vec![
                json!({"id": ITEM_ID, "organizationId": ORGANISATION, "type": 1,
                "name": encrypt(ITEM)?, "login": {"password": encrypt(password)?, "totp": encrypt(seed)?,
                    "uris": [{"uri": encrypt(ITEM_URI)?, "uriChecksum": encrypt(checksum)?}]},
                "viewPassword": true, "organizationUseTotp": organisation_use_totp,
                "creationDate": "2026-01-01T00:00:00Z", "revisionDate": "2026-01-01T00:00:00Z"}),
            ]
        } else {
            Vec::new()
        };
        Ok(json!({"profile": profile, "ciphers": items}))
    };
    let mut ambiguous = make_response(Some(("first token", "otpauth://totp/fixture", true)))?;
    let items = ambiguous["ciphers"]
        .as_array_mut()
        .context("Fixture items")?;
    let mut other = items.first().context("Fixture login")?.clone();
    other["id"] = json!(OTHER_ITEM_ID);
    items.push(other);
    let mut with_archive = ambiguous.clone();
    with_archive["ciphers"][1]["archivedDate"] = json!("2026-01-01T00:00:00Z");
    let replies = [
        make_response(None)?,
        make_response(Some(("first token", "otpauth://totp/fixture", true)))?,
        with_archive,
        make_response(Some(("rotated token", "JBSWY3DPEHPK3PXP", false)))?,
        make_response(None)?,
        ambiguous,
    ];
    let sync_calls = AtomicUsize::new(0);
    Mock::given(method("GET"))
        .and(path("/sync"))
        .and(header("Authorization", "Bearer renewed-fixture"))
        .respond_with(move |_: &Request| {
            replies
                .get(sync_calls.fetch_add(1, Ordering::Relaxed))
                .map_or_else(
                    || ResponseTemplate::new(503),
                    |reply| ResponseTemplate::new(200).set_body_json(reply),
                )
        })
        .expect(7)
        .mount(&mock)
        .await;

    let vault = Bitwarden::login(dir.path(), Uuid::nil(), SYNC_DEADLINE).await?;
    assert_read_results(&vault).await
}

async fn assert_read_results(vault: &Bitwarden) -> Result<()> {
    let by_name = CredentialQuery::Search(ITEM.into());
    let by_id = CredentialQuery::Id(ITEM_ID.into());
    let by_domain = CredentialQuery::Domain("build.example".into());
    let mut observed = Vec::new();
    for query in [&by_name, &by_name, &by_domain, &by_id, &by_id] {
        let value = vault.lookup(query).await?.map(|data| {
            (
                data.password.map(|password| password.to_string()),
                data.totp.map(|code| code.len()),
                data.uri,
                data.domain,
            )
        });
        observed.push(value);
    }
    assert_eq!(
        observed,
        [
            None,
            Some((
                Some("first token".into()),
                None,
                Some(ITEM_URI.into()),
                Some("www.build.example".into())
            )),
            Some((
                Some("first token".into()),
                None,
                Some(ITEM_URI.into()),
                Some("www.build.example".into())
            )),
            Some((
                Some("rotated token".into()),
                Some(6),
                Some(ITEM_URI.into()),
                Some("www.build.example".into())
            )),
            None
        ]
    );
    let error = vault
        .lookup(&by_domain)
        .await
        .expect_err("An ambiguous query must not pick a login");
    assert_matches!(error.downcast_ref::<AmbiguousItem>(), Some(AmbiguousItem));
    let error = vault
        .lookup(&by_id)
        .await
        .expect_err("The vault should reject a failed sync");
    assert_matches!(
        error.downcast_ref::<RefreshError>(),
        Some(RefreshError::HttpStatus(503))
    );
    Ok(())
}

#[derive(Deserialize)]
struct SearchFixture {
    items: Vec<SearchItem>,
    cases: Vec<SearchResult>,
}

#[derive(Deserialize)]
struct SearchItem {
    id: Uuid,
    name: String,
    user: Option<String>,
    password: Option<String>,
    notes: Option<String>,
    uris: Vec<SearchUri>,
    kind: Option<u8>,
    #[serde(default)]
    archived: bool,
    #[serde(default)]
    deleted: bool,
}

#[derive(Deserialize)]
struct SearchUri {
    uri: String,
    #[serde(rename = "match")]
    match_type: Option<u8>,
}

impl SearchItem {
    fn encrypted(&self, key: &SymmetricCryptoKey) -> Result<Value> {
        const DATE: &str = "2026-01-01T00:00:00Z";
        let encrypt = |value: &str| value.encrypt_with_key(key).map(|result| result.to_string());
        let kind = self.kind.unwrap_or(1);
        let mut item = json!({
            "id": self.id,
            "organizationId": ORGANISATION,
            "type": kind,
            "name": encrypt(&self.name)?,
            "notes": self.notes.as_deref().map(encrypt).transpose()?,
            "viewPassword": true,
            "creationDate": DATE,
            "revisionDate": DATE,
            "archivedDate": self.archived.then_some(DATE),
            "deletedDate": self.deleted.then_some(DATE),
        });
        if kind == 1 {
            let uris = self
                .uris
                .iter()
                .map(|entry| Ok(json!({"uri": encrypt(&entry.uri)?, "match": entry.match_type})))
                .collect::<Result<Vec<_>>>()?;
            item["login"] = json!({
                "username": self.user.as_deref().map(encrypt).transpose()?,
                "password": self.password.as_deref().map(encrypt).transpose()?,
                "uris": uris,
            });
        } else if kind == 3 {
            item["card"] = json!({});
        } else {
            item["secureNote"] = json!({"type": 0});
        }
        Ok(item)
    }
}

#[derive(Debug, Deserialize, PartialEq, Eq)]
struct SearchResult {
    query: String,
    outcome: SearchOutcome,
    id: Option<String>,
    #[serde(default)]
    metadata_only: bool,
}

#[derive(Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum SearchOutcome {
    Found,
    Denied,
    Ambiguous,
}

#[tokio::test]
async fn matches_the_bitwarden_cli_search_fixture() -> Result<()> {
    let SearchFixture { items, cases } = serde_json::from_str(include_str!("bw-search.json"))?;
    let Account {
        mut profile,
        unlock,
        public_key,
        ..
    } = version_one_account()?;
    let organisation_key = SymmetricCryptoKey::make(SymmetricKeyAlgorithm::Aes256CbcHmac);
    #[expect(deprecated, reason = "The fixture uses a legacy RSA organisation key")]
    let wrapped = UnsignedSharedKey::encapsulate_key_unsigned(&organisation_key, &public_key)?;
    profile["organizations"] = json!([{"id": ORGANISATION, "key": wrapped.to_string()}]);
    let items = items
        .iter()
        .map(|item| item.encrypted(&organisation_key))
        .collect::<Result<Vec<_>>>()?;
    let mock = MockServer::start().await;
    let directory = tempdir()?;
    write_credentials(directory.path(), &mock)?;
    Mock::given(method("POST"))
        .and(path("/connect/token"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "access_token": "conformance-fixture", "expires_in": 3600,
        })))
        .mount(&mock)
        .await;
    Mock::given(method("GET")).and(path("/sync"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "profile": profile, "userDecryption": {"masterPasswordUnlock": unlock}, "ciphers": items,
        }))).mount(&mock).await;

    let vault = Bitwarden::login(directory.path(), Uuid::nil(), SYNC_DEADLINE).await?;
    let mut observed = Vec::with_capacity(cases.len());
    for case in &cases {
        let lookup = vault
            .lookup(&CredentialQuery::Domain(case.query.clone()))
            .await;
        let (outcome, credential) = match lookup {
            Ok(Some(credential)) => (SearchOutcome::Found, Some(credential)),
            Ok(None) => (SearchOutcome::Denied, None),
            Err(error) if error.is::<AmbiguousItem>() => (SearchOutcome::Ambiguous, None),
            Err(error) => return Err(error),
        };
        observed.push(SearchResult {
            query: case.query.clone(),
            outcome,
            metadata_only: credential.as_ref().is_some_and(|item| {
                item.username.is_none()
                    && item.password.is_none()
                    && item.notes.is_none()
                    && item.totp.is_none()
                    && item.uri.is_none()
                    && item.domain.is_none()
            }),
            id: credential.and_then(|item| item.credential_id),
        });
    }
    assert_eq!(observed, cases);
    Ok(())
}

#[rstest]
#[case::already_upgraded(false)]
#[case::upgraded_while_running(true)]
#[tokio::test]
async fn reads_after_an_account_key_upgrade(#[case] upgrades_during_sync: bool) -> Result<()> {
    let old = version_one_account()?;
    let mut new = version_two_account()?;
    let token = {
        let store = KeyStore::<KeySlotIds>::default();
        let mut ctx = store.context_mut();
        let old_key = ctx.add_local_symmetric_key(old.user_key);
        let new_key = ctx.add_local_symmetric_key(new.user_key);
        V2UpgradeToken::create(old_key, new_key, &ctx)?
    };

    let organisation_key = SymmetricCryptoKey::make(SymmetricKeyAlgorithm::Aes256CbcHmac);
    #[expect(deprecated, reason = "The fixture uses a legacy RSA organisation key")]
    let wrapped = UnsignedSharedKey::encapsulate_key_unsigned(&organisation_key, &new.public_key)?;
    new.profile["organizations"] = json!([{"id": ORGANISATION, "key": wrapped.to_string()}]);
    let item = item_fixture(ITEM_ID, ITEM, None, None)?.encrypted(&organisation_key)?;

    let upgraded = json!({
        "profile": new.profile,
        "userDecryption": {
            "masterPasswordUnlock": old.unlock,
            "v2UpgradeToken": {
                "wrappedUserKey1": token.wrapped_user_key_1.to_string(),
                "wrappedUserKey2": token.wrapped_user_key_2.to_string(),
            }
        },
        "ciphers": [item]
    });
    let initial = if upgrades_during_sync {
        json!({"profile": old.profile, "userDecryption": {"masterPasswordUnlock": old.unlock}, "ciphers": []})
    } else {
        upgraded.clone()
    };

    let mock = MockServer::start().await;
    let directory = tempdir()?;
    let vault = fixture_vault(&mock, directory.path(), [initial, upgraded]).await?;
    let credential = vault
        .lookup(&CredentialQuery::Id(ITEM_ID.into()))
        .await?
        .context("The upgraded account should decrypt the organisation item")?;
    assert_eq!(
        credential.password.as_deref().map(String::as_str),
        Some("synthetic password")
    );
    Ok(())
}

#[tokio::test]
async fn applies_item_type_policy_to_direct_reads_and_search_results() -> Result<()> {
    let mut account = version_one_account()?;
    account.profile["organizations"] = json!([
        {"id": ORGANISATION, "enabled": true, "usePolicies": true, "status": 2},
        {"id": OTHER_ORGANISATION, "enabled": true, "status": 2},
    ]);
    let mut login =
        item_fixture(ITEM_ID, "Delivery login", None, None)?.encrypted(&account.user_key)?;
    login["organizationId"] = Value::Null;
    let mut card = item_fixture(OTHER_ITEM_ID, "Delivery card", Some("card notes"), Some(3))?
        .encrypted(&account.user_key)?;
    card["organizationId"] = Value::Null;
    let organisation_key = SymmetricCryptoKey::make(SymmetricKeyAlgorithm::Aes256CbcHmac);
    #[expect(deprecated, reason = "The fixture uses a legacy RSA organisation key")]
    let wrapped =
        UnsignedSharedKey::encapsulate_key_unsigned(&organisation_key, &account.public_key)?;
    account.profile["organizations"][1]["key"] = json!(wrapped.to_string());
    let mut allowed = item_fixture(THIRD_ITEM_ID, "Shared card", Some("shared notes"), Some(3))?
        .encrypted(&organisation_key)?;
    allowed["organizationId"] = json!(OTHER_ORGANISATION);
    let snapshot = sync_fixture(
        &account,
        &json!([login, card, allowed]),
        &json!([{"id": POLICY, "organizationId": ORGANISATION, "type": 15, "enabled": true}]),
    );
    let mock = MockServer::start().await;
    let directory = tempdir()?;
    let vault = fixture_vault(
        &mock,
        directory.path(),
        std::array::from_fn::<_, 5, _>(|_| snapshot.clone()),
    )
    .await?;
    let mut observed = Vec::new();
    for query in [
        CredentialQuery::Id(OTHER_ITEM_ID.into()),
        CredentialQuery::Search("Delivery card".into()),
        CredentialQuery::Domain("delivery".into()),
        CredentialQuery::Id(THIRD_ITEM_ID.into()),
    ] {
        observed.push(
            vault
                .lookup(&query)
                .await?
                .and_then(|item| item.credential_id),
        );
    }
    assert_eq!(
        observed,
        [None, None, Some(ITEM_ID.into()), Some(THIRD_ITEM_ID.into())]
    );
    Ok(())
}

#[tokio::test]
async fn skips_unreadable_items_during_search_and_keeps_deleted_items_private() -> Result<()> {
    let account = version_one_account()?;
    let mut login = item_fixture(ITEM_ID, ITEM, None, None)?.encrypted(&account.user_key)?;
    login["organizationId"] = Value::Null;
    let mut deleted = login.clone();
    deleted["id"] = json!(THIRD_ITEM_ID);
    deleted["deletedDate"] = json!("2026-01-01T00:00:00Z");

    let mut unreadable = login.clone();
    unreadable["id"] = json!(OTHER_ITEM_ID);
    unreadable["organizationId"] = json!(OTHER_ORGANISATION);
    unreadable["key"] = unreadable["name"].clone();
    let snapshot = sync_fixture(&account, &json!([unreadable, login, deleted]), &json!([]));
    let mock = MockServer::start().await;
    let directory = tempdir()?;
    let vault = fixture_vault(
        &mock,
        directory.path(),
        std::array::from_fn::<_, 6, _>(|_| snapshot.clone()),
    )
    .await?;
    let mut observed = Vec::new();
    for query in [
        CredentialQuery::Search(ITEM.into()),
        CredentialQuery::Domain("build".into()),
        CredentialQuery::Domain(THIRD_ITEM_ID.into()),
        CredentialQuery::Id(THIRD_ITEM_ID.into()),
    ] {
        observed.push(
            vault
                .lookup(&query)
                .await?
                .and_then(|item| item.credential_id),
        );
    }
    assert_eq!(
        observed,
        [Some(ITEM_ID.into()), Some(ITEM_ID.into()), None, None]
    );
    let error = vault
        .lookup(&CredentialQuery::Id(OTHER_ITEM_ID.into()))
        .await
        .expect_err("An unreadable item should report its error when requested directly");
    assert_eq!(error.to_string(), "Could not decrypt a vault item");
    Ok(())
}

fn item_fixture(id: &str, name: &str, notes: Option<&str>, kind: Option<u8>) -> Result<SearchItem> {
    Ok(SearchItem {
        id: id.parse()?,
        name: name.into(),
        user: None,
        password: Some("synthetic password".into()),
        notes: notes.map(str::to_owned),
        uris: vec![],
        kind,
        archived: false,
        deleted: false,
    })
}

fn sync_fixture(account: &Account, ciphers: &Value, policies: &Value) -> Value {
    json!({
        "profile": account.profile,
        "userDecryption": {"masterPasswordUnlock": account.unlock},
        "ciphers": ciphers,
        "policies": [],
        "policiesNew": policies,
    })
}

async fn fixture_vault<const N: usize>(
    mock: &MockServer,
    directory: &Path,
    snapshots: [Value; N],
) -> Result<Bitwarden> {
    write_credentials(directory, mock)?;
    Mock::given(method("POST"))
        .and(path("/connect/token"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "access_token": "fixture", "expires_in": 3600,
        })))
        .mount(mock)
        .await;
    let sync_calls = AtomicUsize::new(0);
    Mock::given(method("GET"))
        .and(path("/sync"))
        .respond_with(move |_: &Request| {
            snapshots
                .get(sync_calls.fetch_add(1, Ordering::Relaxed))
                .map_or_else(
                    || ResponseTemplate::new(503),
                    |snapshot| ResponseTemplate::new(200).set_body_json(snapshot),
                )
        })
        .mount(mock)
        .await;
    Bitwarden::login(directory, Uuid::nil(), SYNC_DEADLINE).await
}

fn write_credentials(directory: &Path, mock: &MockServer) -> Result<()> {
    for (name, value) in [
        ("bitwarden-identity-url", mock.uri()),
        ("bitwarden-api-url", mock.uri()),
        ("bitwarden-client-id", "user.synthetic".into()),
        ("bitwarden-client-secret", "synthetic secret".into()),
        ("bitwarden-master-passphrase", PASSWORD.into()),
    ] {
        fs::write(directory.join(name), value)?;
    }
    Ok(())
}
