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
    inherit (ssh.settings) KexAlgorithms Ciphers PubkeyAcceptedAlgorithms RequiredRSASize;
    managedByHome = homeConfig.home.file ? ".ssh/authorized_keys";
    readsSystemKeys = lib.elem "/etc/ssh/authorized_keys.d/%u" ssh.authorizedKeysFiles;
    inherit (ssh.settings) StrictModes PasswordAuthentication KbdInteractiveAuthentication;
  };
  expected = {
    mode = "0444";
    hostKeys = ["mldsa44-ed25519"];
    KexAlgorithms = ["mlkem768x25519-sha256"];
    Ciphers = ["aes256-gcm@openssh.com"];
    PubkeyAcceptedAlgorithms = "ssh-mldsa44-ed25519,rsa-sha2-512";
    RequiredRSASize = 3072;
    managedByHome = false;
    readsSystemKeys = true;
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
