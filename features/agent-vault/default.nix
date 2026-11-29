{
  dotfiles.features.agent-vault.systemManager = {
    config,
    inputs,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.dotfiles.agentVault;
    secretFile = inputs.secrets + "/${cfg.secretsFile}";
    hasKey = (import ../../lib/sops-keys.nix {inherit lib;}).hasKey secretFile;
    keys = {
      agent-fingerprint = "agent_fingerprint";
      bitwarden-client-id = "client_id";
      bitwarden-client-secret = "client_secret";
      bitwarden-master-passphrase = "master_passphrase";
      relay-url = "relay_url";
    };
    secretName = identifier: "agent-vault-${identifier}";
    endpointCredentials = lib.mapAttrsToList (id: url: "${id}:${pkgs.writeText id url}") {
      bitwarden-api-url = cfg.apiUrl;
      bitwarden-identity-url = cfg.identityUrl;
    };
  in {
    options.dotfiles.agentVault = {
      secretsFile = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = "File in the secrets repository for this Agent Access listener.";
      };
      apiUrl = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "https://api.bitwarden.com";
        description = "Bitwarden Password Manager API URL.";
      };
      identityUrl = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "https://identity.bitwarden.com";
        description = "Bitwarden identity service URL.";
      };
    };

    config = lib.mkIf (builtins.pathExists secretFile) {
      assertions =
        lib.mapAttrsToList (_: key: {
          assertion = hasKey key;
          message = "The Agent Access secrets file ${cfg.secretsFile} must contain ${key}.";
        })
        keys;

      sops.secrets = lib.mapAttrs' (id: key:
        lib.nameValuePair (secretName id) {
          inherit key;
          sopsFile = secretFile;
          mode = "0400";
          restartUnits = ["agent-vault.service"];
        })
      keys;

      environment.systemPackages = [pkgs.agent-vault];

      systemd.services.agent-vault = {
        description = "Serve the dedicated Bitwarden account through Agent Access";
        wantedBy = ["system-manager.target"];
        wants = ["network-online.target"];
        requires = ["sops-install-secrets.service"];
        after = ["network-online.target" "sops-install-secrets.service"];
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.agent-vault} --state-directory %S/agent-vault serve --credentials-directory %d --pairing-file %t/agent-vault/pairing-token --rendezvous-socket %t/agent-vault/rendezvous.sock";
          LoadCredential =
            endpointCredentials
            ++ lib.mapAttrsToList (id: _: "${id}:${config.sops.secrets.${secretName id}.path}") keys;
          DynamicUser = true;
          StateDirectory = "agent-vault";
          StateDirectoryMode = "0700";
          RuntimeDirectory = "agent-vault";
          RuntimeDirectoryMode = "0700";
          UMask = "0077";
          NoNewPrivileges = true;
          LimitCORE = 0;
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };
    };
  };
}
