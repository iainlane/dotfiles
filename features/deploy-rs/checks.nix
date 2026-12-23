{
  lib,
  hosts,
  nodes,
  deployLibFor,
}: let
  # Schema validation must not realise every deployment profile.
  schemaNodes =
    lib.mapAttrs (
      _: node:
        node
        // {
          profiles =
            lib.mapAttrs (_: profile:
              profile // {path = builtins.unsafeDiscardStringContext "${profile.path}";})
            node.profiles;
        }
    )
    nodes;
in
  {system, ...}: let
    inherit (deployLibFor system) deployChecks;
    nativeHosts = lib.filterAttrs (_: host: host.system == system) hosts;
  in
    lib.optionalAttrs (hosts != {}) {
      deploy-schema = lib.lazyDerivation {
        derivation = (deployChecks {nodes = schemaNodes;}).deploy-schema;
        passthru = {
          ci.runOnce = true;
          requiredSystemFeatures = [];
        };
      };
    }
    # The activation check realises every profile of its nodes. One check per
    # node lets CI publish each check with its own host's profiles.
    // lib.mapAttrs' (name: _:
      lib.nameValuePair "deploy-activate-${name}" (lib.lazyDerivation {
        derivation = (deployChecks {nodes = {${name} = nodes.${name};};}).deploy-activate;
        passthru = {
          ci = {
            cohort = "deployment";
            host = name;
          };
          requiredSystemFeatures = [];
        };
      }))
    nativeHosts
