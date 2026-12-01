# LaraPaper, the self-hosted TRMNL server, served on the host's LAN address.
#
# A TRMNL device is given a server URL and fetches screens over plain HTTP. The
# container publishes its port on the host's LAN address for that device, and
# the same address becomes `APP_URL`. The SQLite database and the generated
# images live in named volumes; the backup child uploads them to Cloudflare R2.
{config, ...}: let
  inherit (config.dotfiles) features;
in {
  imports = [./backup];

  dotfiles.features.larapaper = {
    includes = [
      features.containers
      # The port defaults to the host's LAN address, which the network feature
      # derives.
      features.network
      features.larapaper.backup
    ];

    systemManager = {
      config,
      lib,
      pkgs,
      quadlet,
      secrets,
      ...
    }: let
      cfg = config.dotfiles.larapaper;
      paths = import ./paths.nix;

      secretsFile = secrets.path cfg.secretsFile;

      image = pkgs.larapaper-image;

      envTemplate = "larapaper.env";
    in {
      imports = [./options.nix];

      config = {
        assertions = [
          {
            assertion = secrets.hasKey cfg.secretsFile cfg.appKeyKey;
            message = ''
              The sops file ${cfg.secretsFile} is missing from the secrets
              repository, or it has no ${cfg.appKeyKey}. Create it with this
              key:
                ${cfg.appKeyKey}: base64:<32 random bytes, base64-encoded>
            '';
          }
        ];

        sops = {
          secrets.${cfg.appKeyKey}.sopsFile = secretsFile;

          # Laravel reads `APP_KEY` from the process environment. The container
          # mounts the rendered file, so the key never reaches the store or the
          # unit's command line.
          templates.${envTemplate}.content = ''
            APP_KEY=${config.sops.placeholder.${cfg.appKeyKey}}
          '';
        };

        virtualisation.quadlet = {
          networks.larapapernet = {};

          images.${cfg.containerName}.imageConfig = {
            image = "docker-archive:${image}";
            tag = "localhost/${cfg.containerName}:${image.imageTag}";
          };

          volumes = {
            ${paths.databaseVolume} = {};
            ${paths.storageVolume} = {};
          };

          containers.${cfg.containerName} = {
            autoStart = true;

            containerConfig = {
              image = config.virtualisation.quadlet.images.${cfg.containerName}.ref;

              networks = [config.virtualisation.quadlet.networks.larapapernet.ref];

              # The address is `listenAddress`, so a host that also has a routed
              # public address does not serve LaraPaper there.
              publishPorts = [
                "${cfg.listenAddress}:${toString cfg.port}:${toString paths.containerPort}"
              ];

              volumes = quadlet.mounts [
                {
                  source.quadletVolume = paths.databaseVolume;
                  target = paths.databaseDir;
                }
                {
                  source.quadletVolume = paths.storageVolume;
                  target = paths.storageDir;
                }
              ];

              environments = {
                APP_ENV = "production";
                APP_DEBUG = "false";
                APP_URL = cfg.appUrl;
                DB_CONNECTION = "sqlite";
                DB_DATABASE = "${paths.databaseDir}/${paths.databaseFile}";
                TRMNL_PROXY_REFRESH_MINUTES = "15";
                TRUSTED_PROXIES = lib.concatStringsSep "," cfg.trustedProxies;
              };

              environmentFiles = [config.sops.templates.${envTemplate}.path];

              # The container listens above port 1024, so it needs no
              # capabilities.
              dropCapabilities = ["ALL"];
              noNewPrivileges = true;
            };

            unitConfig = {
              Description = "LaraPaper TRMNL server";
              After = ["network-online.target" "sops-install-secrets.service"];
              Wants = ["network-online.target" "sops-install-secrets.service"];
            };
          };
        };
      };
    };
  };
}
