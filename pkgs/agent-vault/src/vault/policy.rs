use std::collections::{HashMap, HashSet};

use anyhow::{Context, Result};
use bitwarden_api_api::models::{
    CipherType as WireCipherType,
    OrganizationUserStatusType::{Accepted, Confirmed},
    PolicyType, SyncResponseModel,
};
use bitwarden_core::OrganizationId;
use bitwarden_vault::CipherType;
use serde::Deserialize;

pub(super) struct ItemRestrictions {
    confirmed: HashSet<OrganizationId>,
    restricted_by_org: HashMap<OrganizationId, Vec<WireCipherType>>,
}

impl ItemRestrictions {
    pub(super) fn from_snapshot(snapshot: &SyncResponseModel) -> Result<Self> {
        let profile = snapshot
            .profile
            .as_ref()
            .context("Sync response has no account profile")?;
        let organizations = profile
            .organizations_new
            .as_deref()
            .or(profile.organizations.as_deref())
            .unwrap_or_default();
        let provider_orgs = profile
            .provider_organizations
            .as_deref()
            .unwrap_or_default()
            .iter()
            .filter_map(|org| org.id.map(OrganizationId::new))
            .collect::<HashSet<_>>();
        let confirmed = organizations
            .iter()
            .filter(|org| org.status == Some(Confirmed))
            .filter_map(|org| org.id.map(OrganizationId::new))
            .chain(provider_orgs.iter().copied())
            .collect();
        let mut restricted_by_org: HashMap<_, Vec<_>> = HashMap::new();

        for policy in snapshot
            .policies_new
            .as_deref()
            .filter(|policies| !policies.is_empty())
            .or(snapshot.policies.as_deref())
            .unwrap_or_default()
        {
            if policy.r#type != Some(PolicyType::RestrictedItemTypesPolicy)
                || policy.enabled != Some(true)
            {
                continue;
            }
            let org_id = policy.organization_id.context(
                "Bitwarden returned an item-type restriction without an organisation ID",
            )?;
            let id = OrganizationId::new(org_id);
            let membership = organizations.iter().find(|org| {
                org.id == Some(org_id) && matches!(org.status, Some(Accepted | Confirmed))
            });
            if provider_orgs.contains(&id)
                || membership.is_some_and(|org| {
                    org.enabled == Some(false) || org.use_policies == Some(false)
                })
            {
                continue;
            }
            let types = match policy.data.as_ref().filter(|data| !data.is_null()) {
                Some(data) => Vec::<WireCipherType>::deserialize(data)
                    .context("Invalid Bitwarden item-type restriction")?,
                None => vec![WireCipherType::Card],
            };
            restricted_by_org.entry(id).or_default().extend(types);
        }
        Ok(Self {
            confirmed,
            restricted_by_org,
        })
    }

    pub(super) fn permits(&self, kind: CipherType, organization: Option<OrganizationId>) -> bool {
        let kind = WireCipherType::from(kind);
        let restricted = self
            .restricted_by_org
            .values()
            .any(|types| types.contains(&kind));
        !restricted
            || organization.is_some_and(|id| {
                self.confirmed.contains(&id)
                    && !self
                        .restricted_by_org
                        .get(&id)
                        .is_some_and(|types| types.contains(&kind))
            })
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;
    use rstest::rstest;
    use serde_json::{Value, json};

    use super::*;

    const ORG: &str = "89a837be-4607-4147-8d00-96f72cd8f279";
    const PROVIDER: &str = "fb011b85-74bd-4304-92f7-1d18a6f457da";
    const STATUSLESS_ORG: &str = "ffd159c5-2f54-414f-a591-5ff66993385c";
    const OTHER_ORG: &str = "9e824831-2e14-4074-a810-9c90abcd0330";

    #[rstest]
    #[case::empty_new_policies(
        json!({"organizations": [{"id": ORG, "status": 2}]}), true, false,
    )]
    #[case::member_of_provider_managed_org(
        json!({"organizations": [{"id": ORG, "status": 2, "providerId": PROVIDER}]}), false, false,
    )]
    #[case::provider_user(
        json!({"organizations": [{"id": ORG, "status": 2}], "providerOrganizations": [{"id": ORG}]}),
        false, true,
    )]
    #[case::accepted_membership(
        json!({
            "organizations": [{"id": ORG, "status": 2, "enabled": false}],
            "organizationsNew": [{"id": ORG, "status": 1, "enabled": true}],
        }),
        false, false,
    )]
    #[case::missing_status(
        json!({"organizations": [{"id": ORG, "usePolicies": false}]}), false, false,
    )]
    #[case::missing_membership(json!({}), false, false)]
    fn enforces_restrictions_from_supported_sync_formats(
        #[case] profile: Value,
        #[case] legacy_policies: bool,
        #[case] personal_card_visible: bool,
    ) -> Result<()> {
        let restrictions = json!([{
            "id": "2232e744-a34d-43fe-87ef-92785b8b0bce",
            "organizationId": ORG,
            "type": 15, "enabled": true,
        }]);
        let mut snapshot = json!({"profile": profile, "policiesNew": [], "policies": []});
        snapshot[if legacy_policies {
            "policies"
        } else {
            "policiesNew"
        }] = restrictions;
        let policy = ItemRestrictions::from_snapshot(&serde_json::from_value(snapshot)?)?;
        let ciphers = [CipherType::Card, CipherType::Login];
        assert_eq!(
            ciphers.map(|kind| policy.permits(kind, None)),
            [personal_card_visible, true],
        );
        Ok(())
    }

    #[test]
    fn allows_card_from_confirmed_organisation_in_new_membership_list() -> Result<()> {
        let snapshot = serde_json::from_value(json!({
            "profile": {"organizationsNew": [
                {"id": ORG, "status": 1},
                {"id": OTHER_ORG, "status": 2},
                {"id": STATUSLESS_ORG}
            ], "providerOrganizations": [{"id": PROVIDER}]},
            "policiesNew": [{"organizationId": ORG, "type": 15, "enabled": true, "data": [3]}]
        }))?;
        let policy = ItemRestrictions::from_snapshot(&snapshot)?;
        let owners = [
            Some(ORG.parse()?),
            Some(OTHER_ORG.parse()?),
            Some(STATUSLESS_ORG.parse()?),
            Some(PROVIDER.parse()?),
        ];
        assert_eq!(
            owners.map(|id| policy.permits(CipherType::Card, id)),
            [false, true, false, true]
        );
        Ok(())
    }
}
