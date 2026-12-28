{config, ...}: let
  inherit (config.dotfiles) features halls;

  sharedToolsets = ["kanban" "context_engine"];

  lan = "192.168.1.0/24";
  iotVlan = "192.168.2.0/24";
  routedPrefix = "2001:8b0:df29::/48";
in {
  dotfiles.hosts.ancaster = {
    inventoryModule.agentsview = {
      server.domain = "agentsdb.orangesquash.org.uk";
      archive.publishing.shared.certificate = ./ancaster/agentsview.pem;
      publishers.hermes.certificate = ./ancaster/agentsview-hermes.pem;
    };
    inventoryModule.ssh.destination = {
      enable = true;
      addresses = ["ancaster.home.orangesquash.org.uk" "ancaster.local" "ancaster.tetra-herring.ts.net"];
      hostKeyFile = ./ancaster/ssh-host.pub;
    };
    os = "generic-linux";
    arch = "aarch64";
    motd = halls.ancaster;
    features = [
      features.adsb
      features.agent-vault
      features.agentsview
      features.agentsview.embeddings
      features.agentsview-server
      features.base
      features.base.ssh.server
      features.containers
      features.deploy-rs
      features.dex
      features.larapaper
      features.matrix
      features.hermes
      features.hermes.agentsview
      features.hermes.identity
      features.hermes.inbox
      features.hermes.webhook
      features.network
      features.nixbuild
      features.unifi
      features.caddy
    ];

    systemModule = {
      config,
      lib,
      pkgs,
      ...
    }: {
      sops.age = {
        keyFile = "/var/lib/sops-nix/key.txt";
        generateKey = true;
        sshKeyPaths = lib.mkForce [];
      };

      environment.etc."networkd-dispatcher/routable.d/50-tailscale".source = pkgs.writeShellScript "tailscale-udp-gro" ''
        ${pkgs.ethtool}/bin/ethtool -K eth0 rx-udp-gro-forwarding on rx-gro-list off
      '';

      dotfiles = {
        network.systemd.network.networks."10-eth0" = {
          matchConfig.Name = "eth0";
          address = [
            "192.168.1.138/24"
            # A second address that the ISP routes to this host; the proxy
            # publishes its ports on it. A /32, because it is routed here and
            # shares no subnet with the LAN.
            "81.187.184.100/32"
            # The host's own address out of the /64 routed here. A /128 leaves
            # the rest of the prefix off-link, so podman accepts a subnet out
            # of the same /64 for the proxy's network.
            "2001:8b0:df29:1a0::/128"
          ];
          networkConfig = {
            Gateway = "192.168.1.100";
            MulticastDNS = "yes";
          };
          linkConfig.RequiredForOnline = "yes";
        };

        # ancaster uses ethernet only.
        network.systemd.network.networks."10-wlan0" = {
          matchConfig.Name = "wlan0";
          linkConfig.ActivationPolicy = "down";
        };

        adsb = {
          secretsFile = "adsb.yaml";
          expose.domain = "adsb.orangesquash.org.uk";
          piaware.expose.domain = "piaware.orangesquash.org.uk";
          fr24.expose.domain = "fr24.orangesquash.org.uk";
        };

        agentVault.secretsFile = "ancaster/host-agent-vault.yaml";

        agentsviewServer.expose = {
          domain = "agents.orangesquash.org.uk";
          auth = true;
        };

        dex.expose = {
          domain = "auth.orangesquash.org.uk";
          auth = false;
        };

        larapaper.trustedProxies = [config.dotfiles.network.lanAddress];

        matrix = {
          serverName = "orangesquash.org.uk";
          botUsername = "godfrey";
          users.iain = {
            admin = true;
            supportUser = true;
          };
          expose = {
            domain = "matrix.orangesquash.org.uk";
            auth = false;
          };
        };

        hermes = {
          identity = {
            name = "Godfrey";
            email = "godfrey@orangesquash.org.uk";
          };
          inbox = {
            matrixRoomId = "!woL3cp6c1ydExPf6Uqk2sTMmksH5g9t5vBGCZq4IXQY";
            matrixUserId = "@iain:orangesquash.org.uk";
          };
          profilePicture = ./ancaster/godfrey;
          matrix = {
            serverName = "orangesquash.org.uk";
            httpUrl = "https://matrix.orangesquash.org.uk";
            username = "godfrey";
            displayName = "Godfrey";
            encryption = true;
          };
          dashboard.expose = {
            domain = "godfrey.orangesquash.org.uk";
            auth = true;
          };
          webhook.expose = {
            domain = "hooks.godfrey.orangesquash.org.uk";
            auth = false;
          };
          contextEngine = "lcm";
          embeddings = {
            baseUrl = "https://openrouter.ai/api/v1";
            apiKeyVariable = "OPENROUTER_API_KEY";
            model = "baai/bge-m3";
          };
          extraDependencyGroups = ["exa"];
          secretEnvFile = "ancaster/host-hermes.yaml";
          secretEnv = {
            GROQ_API_KEY = "groq_api_key";
            OPENROUTER_API_KEY = "openrouter_api_key";
            EXA_API_KEY = "exa_api_key";
            # Hermes' OpenAI-compatible speech backend reads its key from this
            # variable, so the OpenRouter key sends speech through OpenRouter.
            VOICE_TOOLS_OPENAI_KEY = "openrouter_api_key";
          };
          mcp.tokens = {
            browser-rendering = "cloudflare_browser_token";
          };
          settings = {
            # Bundled plugins load unless they are disabled here. Re-enabling
            # `google_chat-platform` also needs its dependency group, which
            # Hermes keeps out of `all` on purpose.
            plugins.disabled = ["raft-platform" "google_chat-platform" "spotify" "a2a-platform"];

            agent.disabled_toolsets = ["computer_use" "browser-cdp"];

            model = {
              provider = "openai-codex";
            };
            agent.reasoning_effort = "high";
            memory = {
              memory_enabled = true;
              user_profile_enabled = true;
              provider = "holographic";
            };
            stt = {
              enabled = true;
              provider = "groq";
            };
            # Image generation runs through the Codex OAuth session, so it
            # needs no OpenAI key.
            image_gen.provider = "openai-codex";
            web.backend = "exa";
            tts = {
              provider = "openai";
              openai = {
                base_url = "https://openrouter.ai/api/v1";
                model = "x-ai/grok-voice-tts-1.0";
                voice = "leo";
                speed = 1.2;
              };
            };
            # Each entry replaces the platform's whole toolset list, so the
            # platform's own toolset has to be listed alongside the shared
            # ones.
            platform_toolsets.signal = ["hermes-signal"] ++ sharedToolsets;
            platform_toolsets.matrix = ["hermes-matrix"] ++ sharedToolsets;

            cron.wrap_response = false;
            timezone = "Europe/London";
            privacy.redact_pii = true;
            security.allow_lazy_installs = false;
            approvals.mode = "smart";

            # The default makes the agent ignore a message in a group room
            # unless the message @mentions it.
            matrix.require_mention = false;

            compression.threshold = 0.85;

            # Keep memory updates silent in chat; the background review still runs.
            display.memory_notifications = "off";

            gateway = {
              strict = true;
              # Hermes always trusts its own media cache, so only the workspace
              # has to be listed here.
              media_delivery_allow_dirs = ["/data/workspace"];
              trust_recent_files = true;
              trust_recent_files_seconds = 600;
            };
          };
        };

        caddy = {
          ipv4Address = "81.187.184.100";
          network.v6 = {
            subnet = "2001:8b0:df29:1a0:c::/80";
            # Without this, netavark gives the bridge the first address in
            # the subnet, which is the address that `ipv6Address` takes.
            gateway = "2001:8b0:df29:1a0:c::ffff";
            range = "2001:8b0:df29:1a0:c::100/120";
          };
          ipv6Address = "2001:8b0:df29:1a0:c::1";
          email = "iain@orangesquash.org.uk";
          originAuth.directSources = [lan iotVlan routedPrefix];
          auth = {
            cookieDomain = ".orangesquash.org.uk";
            secretsFile = "ancaster/host-oauth2-proxy.yaml";
            allow = ["iainlane"];
          };
        };
      };
    };
  };
}
