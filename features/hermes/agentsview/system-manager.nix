{
  config,
  hermesBuilders,
  lib,
  pkgs,
  ...
}: let
  cfg = config.dotfiles.hermes;
  publisher = config.dotfiles.agentsview.publishers.hermes;
  stateDirectory = "hermes-agentsview";
  dataDir = "/var/lib/${stateDirectory}";
  inherit (pkgs) agentsview;
  push = pkgs.writeShellApplication {
    name = "hermes-agentsview-push";
    runtimeInputs = [config.virtualisation.podman.package];
    text = ''
      state="$(podman volume inspect --format '{{.Mountpoint}}' ${hermesBuilders.hermesStateVolume})"
      export HERMES_SESSIONS_DIR="$state/.hermes/sessions"
      exec ${agentsview}/bin/agentsview pg push --watch --interval ${toString cfg.agentsview.interval}s
    '';
  };
in {
  config = lib.mkMerge [
    {dotfiles.hermes.agentsview.present = true;}
    (lib.mkIf publisher.ready {
      systemd.services.hermes-agentsview = {
        description = "Push the Hermes agent's sessions to the shared archive";
        requires = ["sops-install-secrets.service"];
        after = ["network-online.target" "sops-install-secrets.service" "${cfg.container.name}.service"];
        wants = ["network-online.target" "${cfg.container.name}.service"];
        wantedBy = ["system-manager.target"];
        serviceConfig = {
          ExecStart = "${push}/bin/hermes-agentsview-push";
          EnvironmentFile = publisher.environmentFile;
          Environment = ["AGENTSVIEW_DATA_DIR=${dataDir}" "AGENTSVIEW_PG_MACHINE=${publisher.machine}" "HOME=${dataDir}"];
          StateDirectory = stateDirectory;
          WorkingDirectory = dataDir;
          Restart = "on-failure";
          RestartSec = 30;
        };
      };
    })
  ];
}
