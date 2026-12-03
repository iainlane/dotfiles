# Derives every consumer's Nix cache settings from two sources: the caches in
# `lib/nix/cache-settings.nix`, which every host and CI use, and the caches
# that features declare in `nix.binaryCaches` of the host inventories.
{lib}: {
  shared,
  builderCaches,
  publishTenant,
  hostInventories,
}: let
  substituterOf = name: cache:
    if cache.substituter or null != null
    then cache.substituter
    else "https://${name}";

  substitutersOf = lib.mapAttrsToList substituterOf;
  trustedPublicKeysOf = caches: lib.concatMap (cache: cache.publicKeys) (lib.attrValues caches);

  declared = lib.mergeAttrsList (map (inventory: inventory.nix.binaryCaches) (lib.attrValues hostInventories));

  # CI's runners and the remote builder read caches without credentials.
  anonymous = lib.filterAttrs (_: cache: !(cache.requiresCredentials or false)) (shared // declared);

  # The remote builder has no SSH keys, so `builderCaches` adds its signing
  # key to the trusted keys without adding its `ssh://` substituter.
  trustedKeys = trustedPublicKeysOf (anonymous // builderCaches);

  # Nix netrc credentials apply to a whole host name, and the publisher's OIDC
  # session authenticates reads from its own tenant. Cupboard refuses a
  # configuration that also has a cache of another tenant on that host name.
  tenantHost = lib.head (lib.splitString "/" publishTenant);
  readableByPublisher = name: cache: let
    substituter = substituterOf name cache;
  in
    !(lib.hasPrefix "https://${tenantHost}/" substituter)
    || substituter == "https://${publishTenant}"
    || lib.hasPrefix "https://${publishTenant}/" substituter;

  configOf = caches: ''
    extra-substituters = ${lib.concatStringsSep " " (substitutersOf caches)}
    extra-trusted-public-keys = ${lib.concatStringsSep " " trustedKeys}
  '';
in {
  # The settings of a host with these caches in its inventory.
  hostSettings = binaryCaches: let
    caches = shared // binaryCaches;
  in {
    substituters = substitutersOf caches;
    trusted-public-keys = trustedPublicKeysOf caches;
  };

  remoteSubstituters = lib.concatStringsSep "," (substitutersOf anonymous);
  remoteTrustedKeys = lib.concatStringsSep "," trustedKeys;

  substituterConfig = configOf anonymous;
  publishSubstituterConfig = configOf (lib.filterAttrs readableByPublisher anonymous);
}
