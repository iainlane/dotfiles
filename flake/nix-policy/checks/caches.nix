{lib, ...}: {pkgs, ...}: let
  inventory = binaryCaches: {
    nix.binaryCaches =
      lib.mapAttrs (_: cache:
        {
          substituter = null;
          requiresCredentials = false;
        }
        // cache)
      binaryCaches;
  };

  hostInventories = {
    desktop = inventory {
      "tenants.example/t/other".publicKeys = ["other-1:key"];
      "tenants.example/t/own/cache/private" = {
        publicKeys = ["own-1:key"];
        requiresCredentials = true;
      };
    };
    server = inventory {};
  };

  caches = import ../caches.nix {inherit lib;} {
    shared = {
      "shared.example".publicKeys = ["shared-1:key"];
      "tenants.example/t/own".publicKeys = ["own-1:key"];
    };
    builderCaches.builder = {
      substituter = "ssh://builder.example";
      publicKeys = ["builder-1:key"];
    };
    publishTenant = "tenants.example/t/own";
    inherit hostInventories;
  };

  actual = {
    inherit (caches) remoteSubstituters remoteTrustedKeys substituterConfig publishSubstituterConfig;
    hosts = lib.mapAttrs (_: inventory: caches.hostSettings inventory.nix.binaryCaches) hostInventories;
  };

  expected = {
    remoteSubstituters = "https://shared.example,https://tenants.example/t/other,https://tenants.example/t/own";
    remoteTrustedKeys = "builder-1:key,shared-1:key,other-1:key,own-1:key";
    substituterConfig = ''
      extra-substituters = https://shared.example https://tenants.example/t/other https://tenants.example/t/own
      extra-trusted-public-keys = builder-1:key shared-1:key other-1:key own-1:key
    '';
    publishSubstituterConfig = ''
      extra-substituters = https://shared.example https://tenants.example/t/own
      extra-trusted-public-keys = builder-1:key shared-1:key other-1:key own-1:key
    '';
    hosts = {
      desktop = {
        substituters = [
          "https://shared.example"
          "https://tenants.example/t/other"
          "https://tenants.example/t/own"
          "https://tenants.example/t/own/cache/private"
        ];
        trusted-public-keys = ["shared-1:key" "other-1:key" "own-1:key" "own-1:key"];
      };
      server = {
        substituters = ["https://shared.example" "https://tenants.example/t/own"];
        trusted-public-keys = ["shared-1:key" "own-1:key"];
      };
    };
  };
in
  {
    checks.nix-cache-settings = assert lib.assertMsg (actual == expected)
    "The cache settings differ from the expected ones: ${builtins.toJSON actual}";
      pkgs.runCommandLocal "nix-cache-settings" {} "touch $out";
  }.checks
