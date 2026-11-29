use std::{borrow::Cow, net::Ipv6Addr};

use anyhow::{Context, Result};
use ap_client::CredentialQuery;
use bitwarden_vault::{CipherType, CipherView, UriMatchType};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;
use zeroize::Zeroizing;

pub(super) enum Selection<'a> {
    Id(Uuid),
    Name(&'a str),
    BitwardenSearch(Vec<String>),
}

impl<'a> Selection<'a> {
    pub(super) fn from_query(query: &'a CredentialQuery) -> Result<Option<Self>> {
        match query {
            CredentialQuery::Id(id) => Ok(Some(Self::Id(
                Uuid::parse_str(id).context("Invalid vault item ID")?,
            ))),
            CredentialQuery::Search(name) => Ok(Some(Self::Name(name))),
            CredentialQuery::Domain(query) => {
                if query.len() == 36
                    && let Ok(id) = Uuid::parse_str(query)
                {
                    return Ok(Some(Self::Id(id)));
                }
                let search = query.trim_matches(search_whitespace);
                if search.is_empty() {
                    return Ok(None);
                }
                let terms = normalize(search)
                    .split(search_whitespace)
                    .filter(|term| !term.is_empty())
                    .map(str::to_owned)
                    .collect();
                Ok(Some(Self::BitwardenSearch(terms)))
            }
        }
    }

    pub(super) fn id(&self) -> Option<Uuid> {
        match self {
            Self::Id(id) => Some(*id),
            _ => None,
        }
    }

    pub(super) fn ignores_archived(&self) -> bool {
        matches!(self, Self::BitwardenSearch(_))
    }

    pub(super) fn matches(&self, view: &CipherView) -> bool {
        match self {
            Self::Id(_) => true,
            Self::Name(name) => view.name == *name,
            Self::BitwardenSearch(terms) => !view.partial && matches_terms(view, terms),
        }
    }
}

fn matches_terms(view: &CipherView, terms: &[String]) -> bool {
    let name = normalize(&view.name);
    let subtitle = subtitle(view).map(|value| Zeroizing::new(normalize(&value)));
    let notes = view
        .notes
        .as_deref()
        .map(|value| Zeroizing::new(normalize(value)));
    let id = view.id.map(|id| id.to_string());
    let hosts = view
        .login
        .iter()
        .flat_map(|login| login.uris.iter().flatten())
        .filter(|entry| entry.r#match != Some(UriMatchType::RegularExpression))
        .filter_map(|entry| entry.uri.as_deref().and_then(hostname))
        .map(|host| normalize(&host))
        .collect::<Vec<_>>();

    terms.iter().all(|term| {
        name.contains(term)
            || id
                .as_ref()
                .is_some_and(|id| term.len() >= 8 && id.starts_with(term))
            || subtitle
                .as_ref()
                .is_some_and(|subtitle| subtitle.contains(term))
            || hosts.iter().any(|host| host.contains(term))
            || notes.as_ref().is_some_and(|notes| notes.contains(term))
    })
}

fn subtitle(view: &CipherView) -> Option<Cow<'_, str>> {
    match view.r#type {
        CipherType::Login => {
            let login = view.login.as_ref()?;
            login
                .username
                .as_deref()
                .filter(|username| !username.is_empty())
                .or_else(|| {
                    login
                        .fido2_credentials
                        .as_ref()?
                        .first()?
                        .user_name
                        .as_deref()
                })
                .map(Cow::Borrowed)
        }
        CipherType::Card => {
            let card = view.card.as_ref()?;
            let brand = card.brand.as_deref();
            let Some(number) = &card.number else {
                return brand.map(Cow::Borrowed);
            };
            let digits = number.encode_utf16().collect::<Vec<_>>();
            let count =
                if digits.len() >= 5 && (number.starts_with("34") || number.starts_with("37")) {
                    5
                } else {
                    4
                };
            let Some(start) = digits.len().checked_sub(count) else {
                return brand.map(Cow::Borrowed);
            };
            let suffix = format!("*{}", String::from_utf16_lossy(&digits[start..]));
            Some(Cow::Owned(join([brand, Some(&suffix)], ", ")))
        }
        CipherType::Identity => {
            let identity = view.identity.as_ref()?;
            Some(Cow::Owned(join(
                [
                    identity.first_name.as_deref(),
                    identity.last_name.as_deref(),
                ],
                " ",
            )))
        }
        CipherType::SecureNote => None,
        CipherType::SshKey => Some(Cow::Borrowed(&view.ssh_key.as_ref()?.fingerprint)),
        CipherType::BankAccount => view
            .bank_account
            .as_ref()?
            .bank_name
            .as_deref()
            .map(Cow::Borrowed),
        CipherType::DriversLicense => {
            let license = view.drivers_license.as_ref()?;
            let name = join(
                [license.first_name.as_deref(), license.last_name.as_deref()],
                " ",
            );
            Some(Cow::Owned(join(
                [Some(&name), license.issuing_state.as_deref()],
                ", ",
            )))
        }
        CipherType::Passport => {
            let passport = view.passport.as_ref()?;
            let name = join(
                [passport.given_name.as_deref(), passport.surname.as_deref()],
                " ",
            );
            Some(Cow::Owned(join(
                [Some(&name), passport.issuing_country.as_deref()],
                ", ",
            )))
        }
    }
}

fn join(values: [Option<&str>; 2], separator: &str) -> String {
    match values.map(|part| part.filter(|text| !text.is_empty())) {
        [Some(left), Some(right)] => format!("{left}{separator}{right}"),
        [Some(value), None] | [None, Some(value)] => value.to_owned(),
        [None, None] => String::new(),
    }
}

// Preserve Unicode and IP spellings because Bitwarden searches the extracted
// text.
fn hostname(uri: &str) -> Option<String> {
    let uri = uri.trim_matches(search_whitespace);
    if ["about:", "data:", "file:"]
        .iter()
        .any(|prefix| uri.starts_with(prefix))
    {
        return None;
    }
    let uri = uri.replace(['\t', '\r', '\n'], "");
    if is_ipv6(&uri) {
        return Some(uri.to_lowercase());
    }
    let authority = uri_authority(&uri)?.split(['/', '?', '#']).next()?;
    let host = authority.rsplit('@').next()?;
    if let Some(bracketed) = host.strip_prefix('[') {
        let (address, suffix) = bracketed.split_once(']')?;
        return ((suffix.is_empty() || suffix.starts_with(':')) && is_ipv6(address))
            .then(|| address.to_lowercase());
    }
    if host.matches(':').count() > 1 {
        return is_ipv6(host).then(|| host.to_lowercase());
    }
    let host = host.split(':').next()?.trim_end_matches('.');
    if host.is_empty() || host.encode_utf16().count() > 255 {
        return None;
    }
    let labels = host.strip_prefix('.').unwrap_or(host);
    labels
        .split('.')
        .all(|label| {
            !label.is_empty()
                && label.encode_utf16().count() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.chars().all(|ch| {
                    !ch.is_ascii() || ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_')
                })
        })
        .then(|| host.to_lowercase())
}

fn is_ipv6(address: &str) -> bool {
    !address.contains('.') && address.parse::<Ipv6Addr>().is_ok()
}

fn uri_authority(uri: &str) -> Option<&str> {
    if let Some(authority) = uri.strip_prefix("//") {
        return Some(authority);
    }
    // The CLI treats the first ":/" as a scheme delimiter, even inside a query.
    if let Some((prefix, _)) = uri.split_once(":/")
        && !prefix.bytes().all(scheme_byte)
    {
        return None;
    }
    let Some((scheme, rest)) = uri.split_once(':').filter(|(prefix, _)| {
        prefix.starts_with(|ch: char| ch.is_ascii_alphabetic()) && prefix.bytes().all(scheme_byte)
    }) else {
        return Some(uri);
    };

    let special = match scheme.to_ascii_lowercase().as_str() {
        "ftp" | "http" | "https" | "ws" | "wss" => rest.trim_start_matches(['/', '\\']),
        "file" if rest.starts_with(['/', '\\']) => {
            rest.strip_prefix(['/', '\\'])?.strip_prefix(['/', '\\'])?
        }
        _ => {
            if let Some(authority) = rest.strip_prefix("//") {
                return Some(authority);
            }
            let authority = rest.split(['/', '\\', '?', '#']).next()?;
            return (authority.contains('@')
                || (!authority.is_empty() && authority.bytes().all(|byte| byte.is_ascii_digit())))
            .then_some(uri);
        }
    };
    special.split('\\').next()
}

fn scheme_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.')
}

fn normalize(value: &str) -> String {
    value
        .to_lowercase()
        .nfd()
        .filter(|character| !('\u{300}'..='\u{36f}').contains(character))
        .collect()
}

fn search_whitespace(character: char) -> bool {
    character == '\u{feff}' || (character.is_whitespace() && character != '\u{85}')
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;
    use rstest::rstest;
    use serde_json::json;

    use super::*;

    #[rstest]
    #[case::hostname_substring("netflix.com", true)]
    #[case::title_and_subtitle("VIDEO ada", true)]
    #[case::terms_across_fields("blue NETFLIX.COM shared", true)]
    #[case::missing_term("video green", false)]
    #[case::uuid_prefix("A9D92711", true)]
    #[case::shorter_uuid_prefix("a9d9271", false)]
    #[case::regex_uri("regex-only.test", false)]
    #[case::never_autofill_uri("only-first.test", true)]
    #[case::unicode_hostname("MÜNCHEN.EXAMPLE", true)]
    #[case::path_only("path-only.test", false)]
    #[case::empty(" \t ", false)]
    fn domain_queries_use_bitwarden_item_search(
        #[case] domain: &str,
        #[case] expected: bool,
    ) -> Result<()> {
        let view: CipherView = serde_json::from_value(json!({
            "id": "a9d92711-d7ec-4173-a368-e55bc7425ba1",
            "collectionIds": [],
            "name": "Vídeo shared",
            "notes": "blue team",
            "type": 1,
            "login": {
                "username": "Ada",
                "uris": [
                    {"uri": "https://www.netflix.com/path-only.test"},
                    {"uri": "https://only-first.test", "match": 5},
                    {"uri": "https://regex-only.test", "match": 4},
                    {"uri": "https://München.example/login"}
                ]
            },
            "favorite": false,
            "reprompt": 0,
            "organizationUseTotp": false,
            "edit": true,
            "viewPassword": true,
            "creationDate": "2026-01-01T00:00:00Z",
            "revisionDate": "2026-01-01T00:00:00Z"
        }))?;
        let query = CredentialQuery::Domain(domain.to_owned());
        let matches =
            Selection::from_query(&query)?.is_some_and(|selection| selection.matches(&view));
        assert_eq!(matches, expected);
        Ok(())
    }

    #[rstest]
    #[case::upper_case("https://Example.COM./login", Some("example.com"))]
    #[case::unicode("https://MÜNCHEN.example/", Some("münchen.example"))]
    #[case::encoded_idn("https://xn--mnchen-3ya.example/", Some("xn--mnchen-3ya.example"))]
    #[case::unusual_port("work.example:99999", Some("work.example"))]
    #[case::userinfo("user:pass@service.test/logon", Some("service.test"))]
    #[case::ipv6("https://[0:0:0:0:0:0:0:1]", Some("0:0:0:0:0:0:0:1"))]
    #[case::mapped_ipv6("http://[::ffff:192.168.0.1]", None)]
    #[case::file_scheme("file://fileserver/share", None)]
    #[case::uppercase_file_scheme("FILE://fileserver/share", Some("fileserver"))]
    #[case::schemeless_redirect("example.net/login?to=https://dest.net", None)]
    #[case::absolute_redirect("https://example.net/login?to=https://dest.net", Some("example.net"))]
    #[case::schemeless_query("example.net/login?to=dest.net", Some("example.net"))]
    #[case::unc_path(r"\\fileserver\share", None)]
    #[case::relative_backslash(r"fileserver\share", None)]
    #[case::scheme_relative_backslash(r"//fileserver\share", None)]
    #[case::file_authority_backslash(r"FILE://fileserver\share", Some("fileserver"))]
    #[case::file_path("FILE:///fileserver/share", None)]
    #[case::file_host_and_port("FILE:8443/admin", Some("file"))]
    #[case::file_host_with_userinfo("FILE:user@fileserver/share", Some("fileserver"))]
    #[case::file_windows_authority(r"FILE:\\fileserver\share", Some("fileserver"))]
    #[case::file_mixed_separators(r"FILE:/\fileserver\share", Some("fileserver"))]
    #[case::file_single_backslash(r"FILE:\fileserver\share", None)]
    #[case::file_triple_backslash(r"FILE:\\\fileserver\share", None)]
    #[case::bad_dns_label("https://-foo.example", None)]
    #[case::relative_path("/example.com/path", None)]
    #[case::opaque_scheme("mailto:example.com", None)]
    fn extracts_hostnames_like_bitwarden(#[case] uri: &str, #[case] expected: Option<&str>) {
        assert_eq!(hostname(uri).as_deref(), expected);
    }
}
