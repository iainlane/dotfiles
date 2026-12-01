{
  lib,
  pkgs,
  ...
}: let
  inventory = destination: {
    ssh.destination =
      {
        enable = false;
        hostName = "unused";
        aliases = [];
      }
      // destination;
  };

  evaluate = hostInventories:
    (lib.evalModules {
      modules = [
        (import ./hosts.nix {inherit lib hostInventories;})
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
    server = inventory {
      enable = true;
      hostName = "server.example";
      aliases = ["alias"];
    };
    laptop = inventory {};
  };

  clashing = evaluate {
    first = inventory {
      enable = true;
      aliases = ["shared"];
    };
    second = inventory {
      enable = true;
      aliases = ["shared"];
    };
  };

  actual = {
    inherit (rendered.programs.ssh) settings;
    failures = map (assertion: assertion.message) (lib.filter (assertion: !assertion.assertion) (rendered.assertions ++ clashing.assertions));
  };

  expected = {
    settings = {
      server = {
        HostName = "server.example";
        User = "fixture";
      };
      alias = {
        HostName = "server.example";
        User = "fixture";
      };
    };
    failures = ["These SSH destination names are used by more than one host: shared"];
  };
in {
  ssh-destinations = assert lib.assertMsg (actual == expected) "SSH destinations render differently from the expected Host blocks.";
    pkgs.runCommandLocal "ssh-destinations" {} "touch $out";
}
