{lib, ...}: {
  options.nix.binaryCaches = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        publicKeys = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.str;
          description = "The keys that sign the cache's paths.";
        };
        substituter = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "The substituter URL, when it is not `https://` followed by the cache's name.";
        };
        requiresCredentials = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether Nix needs credentials to read the cache. The settings for CI and for the remote builder leave such a cache out, and a workflow that has the credentials adds it itself.";
        };
      };
    });
    default = {};
    description = "The binary caches that the host's features need, each keyed by its host name and path. The host trusts them in addition to the caches in `lib/nix/cache-settings.nix`.";
  };
}
