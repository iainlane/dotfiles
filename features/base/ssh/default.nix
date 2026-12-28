{
  config,
  hostInventories,
  lib,
  ...
}: let
  destinations = lib.mapAttrs (_: inventory: inventory.ssh.destination) hostInventories;
  loginKeys =
    lib.mapAttrs (_: inventory:
      map (file: lib.removeSuffix "\n" (builtins.readFile file)) inventory.ssh.loginKeyFiles)
    hostInventories;
in {
  flake.sshDestinations = destinations;
  flake.sshLoginKeys = loginKeys;

  dotfiles = {
    inventorySchema = ./inventory-schema.nix;
    features.base.ssh = {
      checks = ./hosts-check.nix;
      homeManager = ./home-manager.nix;
      hosts = {
        includes = [config.dotfiles.features.base.ssh];
        homeManager = import ./hosts.nix {inherit lib destinations;};
      };
      server = {
        checks = ./authorized-keys-check.nix;
        includes = [config.dotfiles.features.base.ssh];
        systemManager = {
          config,
          hostInventory,
          username,
          ...
        }: {
          users.users.${username}.openssh.authorizedKeys.keys = lib.unique (lib.concatLists (lib.attrValues loginKeys));

          programs.ssh.setXAuthLocation = true;
          systemd.services.ssh-system-manager.reloadTriggers = [config.environment.etc."ssh/sshd_config".source];
          services.openssh = {
            enable = true;
            authorizedKeysInHomedir = false;
            hostKeys = [
              {
                path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
                type = "mldsa44-ed25519";
              }
            ];
            sftpServerExecutable = "/usr/lib/openssh/sftp-server";
            settings = {
              AcceptEnv = ["LANG" "LC_*" "COLORTERM" "NO_COLOR"];
              X11Forwarding = true;
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
              KexAlgorithms = hostInventory.ssh.destination.algorithms.keyExchange;
              Ciphers = ["aes256-gcm@openssh.com"];
              Macs = ["hmac-sha2-512-etm@openssh.com"];
              PubkeyAcceptedAlgorithms = "ssh-mldsa44-ed25519";
            };
          };
        };
      };
    };
  };
}
