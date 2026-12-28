{
  lib,
  pkgs,
  ...
}: let
  inventory = settings:
    (lib.evalModules {
      specialArgs.hostConfig.hostname = "unused";
      modules = [./inventory-schema.nix {ssh = settings;}];
    }).config.ssh;

  destination = settings: (inventory {destination = settings;}).destination;

  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINDYu/tqrSXrIyEYO3NEAhfZXgZqFTYJa3YBy7W9T8pg";
  knownHosts = pkgs.writeText "ssh-known-hosts" "server.example,server.local ${hostKey}\n";

  evaluate = destinations:
    (lib.evalModules {
      specialArgs = {inherit pkgs;};
      modules = [
        (import ./hosts.nix {inherit lib destinations;})
        {
          options = {
            assertions = lib.mkOption {type = lib.types.listOf lib.types.raw;};
            home.username = lib.mkOption {type = lib.types.str;};
            programs.ssh.settings = lib.mkOption {type = lib.types.attrsOf lib.types.raw;};
          };
          config.home.username = "fixture";
        }
      ];
    }).config;

  rendered = evaluate {
    server = destination {
      enable = true;
      hostName = "server.example";
      aliases = ["alias"];
      addresses = ["server.local"];
      hostKeyFile = builtins.toFile "host.pub" (hostKey + "\n");
      algorithms = {
        keyExchange = ["mlkem768x25519-sha256" "sntrup761x25519-sha512"];
        hostKey = ["ssh-ed25519"];
      };
    };
    plain = destination {
      enable = true;
      hostName = "plain";
    };
    legacy = destination {
      enable = true;
      hostName = "legacy";
      algorithms.hostKey = ["ssh-ed25519"];
      algorithms.keyExchange = null;
    };
    laptop = destination {};
  };

  clashing = evaluate {
    first = destination {
      enable = true;
      hostName = "first";
      aliases = ["shared"];
    };
    second = destination {
      enable = true;
      hostName = "second";
      addresses = ["SHARED"];
    };
  };

  actual = {
    inherit (rendered.programs.ssh) settings;
    failures = map (assertion: assertion.message) (lib.filter (assertion: !assertion.assertion) (rendered.assertions ++ clashing.assertions));
  };

  expected = {
    settings = let
      server = {
        KexAlgorithms = "mlkem768x25519-sha256,sntrup761x25519-sha512";
        HostKeyAlgorithms = "ssh-ed25519";
        GlobalKnownHostsFile = toString knownHosts;
        StrictHostKeyChecking = "yes";
        User = "fixture";
      };
    in {
      server = server // {HostName = "server.example";};
      alias = server // {HostName = "server.example";};
      "server.example" = server // {HostName = "server.example";};
      "server.local" = server // {HostName = "server.local";};
      plain = {
        HostName = "plain";
        User = "fixture";
        HostKeyAlgorithms = "ssh-mldsa44-ed25519";
        KexAlgorithms = "mlkem768x25519-sha256";
      };
      legacy = {
        HostName = "legacy";
        User = "fixture";
        HostKeyAlgorithms = "ssh-ed25519";
      };
    };
    failures = ["These SSH destination names are used by more than one host: shared"];
  };

  firstKey = "${hostKey} first";
  secondKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFwhTBVOtztHlHOmO0KO/VQcD8d7TgvNyH3QlLBjI9Yc second";
  sshFeature = import ./default.nix {
    inherit lib;
    config.dotfiles.features.base.ssh = {};
    hostInventories = {
      first.ssh = inventory {
        loginKeyFiles = [(builtins.toFile "first.pub" (firstKey + "\n"))];
      };
      second.ssh = inventory {
        loginKeyFiles = [(builtins.toFile "duplicate.pub" firstKey) (builtins.toFile "second.pub" secondKey)];
      };
      server.ssh = inventory {destination.enable = true;};
    };
  };

  authorizedKeys = sshFeature.dotfiles.features.base.ssh.server.systemManager {
    config = {};
    hostInventory = inventory {destination.enable = true;};
    username = "fixture";
  };
  loginKeys = {
    byHost = sshFeature.flake.sshLoginKeys;
    users = authorizedKeys.users.users;
  };
  expectedLoginKeys = {
    byHost = {
      first = [firstKey];
      second = [firstKey secondKey];
      server = [];
    };
    users.fixture.openssh.authorizedKeys.keys = [firstKey secondKey];
  };
in {
  ssh-destinations = assert lib.assertMsg (actual == expected) "SSH destinations render differently from the expected Host blocks.";
    pkgs.runCommandLocal "ssh-destinations" {} "touch $out";

  ssh-authorized-keys = assert lib.assertMsg (loginKeys == expectedLoginKeys) "System Manager must authorise each registered SSH login key once.";
    pkgs.runCommandLocal "ssh-authorized-keys" {} "touch $out";
}
