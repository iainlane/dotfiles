{
  homeConfig,
  hostConfig,
  systemConfig,
}: {
  lib,
  pkgs,
  ...
}: let
  inherit (homeConfig.home) username;
  inherit (systemConfig.environment) etc;
  keys = etc."ssh/authorized_keys.d/${username}";
  ssh = systemConfig.services.openssh;
  actual = {
    inherit (keys) mode;
    hostKeys = map (key: key.type) ssh.hostKeys;
    inherit (ssh.settings) KexAlgorithms Ciphers PubkeyAcceptedAlgorithms;
    managedByHome = homeConfig.home.file ? ".ssh/authorized_keys";
    inherit (ssh) authorizedKeysFiles;
    reloadTriggers = map toString systemConfig.systemd.services.ssh-system-manager.reloadTriggers;
    inherit (ssh.settings) StrictModes PasswordAuthentication KbdInteractiveAuthentication;
  };
  expected = {
    mode = "0444";
    hostKeys = ["mldsa44-ed25519"];
    KexAlgorithms = ["mlkem768x25519-sha256"];
    Ciphers = ["aes256-gcm@openssh.com"];
    PubkeyAcceptedAlgorithms = "ssh-mldsa44-ed25519";
    managedByHome = false;
    authorizedKeysFiles = ["/etc/ssh/authorized_keys.d/%u"];
    reloadTriggers = [(toString etc."ssh/sshd_config".source)];
    StrictModes = true;
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
  };
in {
  "host-evaluation-ssh-authorized-keys-${hostConfig.name}" = lib.lazyDerivation {
    passthru.requiredSystemFeatures = [];
    derivation = assert lib.assertMsg (actual == expected) "Unexpected SSH settings for ${hostConfig.name}: ${builtins.toJSON actual}";
      pkgs.runCommandLocal "ssh-authorized-keys-${hostConfig.name}" {} ''
        ${lib.getExe' pkgs.openssh "ssh-keygen"} -lf ${keys.source}
        touch "$out"
      '';
  };
}
