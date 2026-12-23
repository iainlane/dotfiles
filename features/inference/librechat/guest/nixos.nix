# The conversation guest, a NixOS virtual machine that runs one conversation's
# code and local MCP servers. `dotfiles.systems.librechat-guest` composes it,
# and the host's LibreChat module starts it from `system.build.librechat`.
{
  agentSkills,
  config,
  lib,
  mcpServers,
  modulesPath,
  nixpkgs,
  pkgs,
  pkgs-unstable,
  ...
}: let
  cfg = config.dotfiles.inference.librechat.guest;

  # The guest's LibreChat components talk to the host services, so they come
  # from unstable, as the host's do.
  inherit (pkgs-unstable) librechat-code librechat-guest;
  inherit (librechat-code) runtimes runner;

  harnesses = import ../../../../lib/ai/harnesses.nix {inherit lib;};
  skillTree = import ../../../../lib/ai/skill-tree.nix {inherit lib pkgs;};

  archiveCli = pkgs.writeShellScriptBin "agentsview" ''
    exec ${lib.getExe librechat-guest} archive "$@"
  '';

  guestSkills = harnesses.allowedFor "librechat" agentSkills.skills;

  skillPackages = lib.unique (lib.concatMap (skill: skill.runtimeDependencies (pkgs // {agentsview = archiveCli;})) (lib.attrValues guestSkills));

  # The host connects to every server that has a remote form, so the guest
  # runs only the servers that have just a stdio form.
  localServers =
    lib.mapAttrs (name: server:
      server.stdio
      // lib.optionalAttrs (name == "playwright") {
        args = (server.stdio.args or []) ++ ["--proxy-server" "http://10.0.2.100:3128"];
      })
    (lib.filterAttrs (_: server: server.remote == null && server.stdio != null) (harnesses.allowedFor "librechat" mcpServers));

  workspaceUid = 200000;
  workspaceGid = 200000;
  tools = pkgs.buildEnv {
    name = "librechat-guest-tools";
    paths = (with pkgs; [bash coreutils curl findutils git gh gnugrep gnused jq nix nodejs_24 ripgrep cacert]) ++ [runtimes.bun runtimes.python314 archiveCli] ++ skillPackages;
    pathsToLink = ["/bin"];
  };
  proxyEnvironment = {
    HOME = "/work";
    PATH = "/work/.local/state/nix/profiles/profile/bin:/work/.local/bin:/usr/bin:/bin";
    XDG_STATE_HOME = "/work/.local/state";
    NIX_REMOTE = "daemon";
    NIX_PATH = "nixpkgs=${nixpkgs}";
    NIX_SSL_CERT_FILE = "/run/librechat-guest/ca-bundle.crt";
    HTTP_PROXY = "http://10.0.2.100:3128";
    HTTPS_PROXY = "http://10.0.2.100:3128";
    http_proxy = "http://10.0.2.100:3128";
    https_proxy = "http://10.0.2.100:3128";
    NO_PROXY = "localhost,127.0.0.1,::1,10.0.2.101,10.0.2.102";
    no_proxy = "localhost,127.0.0.1,::1,10.0.2.101,10.0.2.102";
    NODE_USE_ENV_PROXY = "1";
    SSL_CERT_FILE = "/run/librechat-guest/ca-bundle.crt";
    REQUESTS_CA_BUNDLE = "/run/librechat-guest/ca-bundle.crt";
    CURL_CA_BUNDLE = "/run/librechat-guest/ca-bundle.crt";
    GIT_SSL_CAINFO = "/run/librechat-guest/ca-bundle.crt";
    NODE_EXTRA_CA_CERTS = "/run/librechat-guest/ca-bundle.crt";
    GH_TOKEN = "iron-github-placeholder";
    XDG_DATA_HOME = "/usr/share";
  };
  runtime = language: package: version: executable: aliases:
    pkgs.runCommand "librechat-${language}-runtime" {} ''
      directory="$out/${language}/${version}"
      mkdir -p "$directory"
      touch "$directory/.package-installed"
      cp ${pkgs.writeText "pkg-info.json" (builtins.toJSON {inherit language version aliases;})} "$directory/pkg-info.json"
      cp ${pkgs.writeText "runtime.env" (lib.concatStringsSep "\n" (lib.mapAttrsToList (key: value: "${key}=${value}") proxyEnvironment))} "$directory/.env"
      cat > "$directory/run" <<'SCRIPT'
      #!${lib.getExe pkgs.bash}
      export HOME=/work
      exec ${package}/bin/${executable} "$@"
      SCRIPT
      chmod +x "$directory/run"
    '';
  packages = pkgs.symlinkJoin {
    name = "librechat-code-runtimes";
    paths = [
      (runtime "bash" runtimes.bash (builtins.replaceStrings ["p"] ["."] runtimes.bash.version) "bash" ["sh"])
      (runtime "node" runtimes.nodejs_24 runtimes.nodejs_24.version "node" ["nodejs"])
      (runtime "python" runtimes.python314 runtimes.python314.python.version "python3" ["py"])
      (runtime "bun-js" runtimes.bun runtimes.bun.version "bun" ["javascript" "js" "bun"])
      (runtime "bun-ts" runtimes.bun runtimes.bun.version "bun" ["typescript" "ts"])
    ];
  };
  jail = pkgs.writeText "librechat-nsjail.cfg" ''
    name: "librechat-conversation"
    mode: ONCE
    cwd: "/mnt/data"
    no_pivotroot: true
    keep_env: false
    keep_caps: false
    clone_newnet: false
    clone_newuser: true
    clone_newns: true
    clone_newpid: true
    clone_newipc: true
    clone_newuts: true
    clone_newcgroup: true
    mount_proc: false
    mount { src: "/usr" dst: "/usr" is_bind: true rw: false }
    mount { src: "/work" dst: "/work" is_bind: true rw: true nosuid: true nodev: true }
    mount { src: "${pkgs.writeText "librechat-passwd" "workspace:x:65534:65534::/work:/bin/bash\n"}" dst: "/etc/passwd" is_bind: true rw: false }
    mount { src: "${pkgs.writeText "librechat-group" "workspace:x:65534:\n"}" dst: "/etc/group" is_bind: true rw: false }
    mount { src: "/etc/nix/nix.conf" dst: "/etc/nix/nix.conf" is_bind: true rw: false }
    mount { src: "/etc/nix/registry.json" dst: "/etc/nix/registry.json" is_bind: true rw: false }
    mount { src: "/etc/gitconfig" dst: "/etc/gitconfig" is_bind: true rw: false }
    mount { src: "/nix/store" dst: "/nix/store" is_bind: true rw: false }
    mount { src: "/nix/var/nix/daemon-socket" dst: "/nix/var/nix/daemon-socket" is_bind: true rw: false }
    mount { src: "/run/librechat-guest" dst: "/run/librechat-guest" is_bind: true rw: false }
    mount { src: "/dev/null" dst: "/dev/null" is_bind: true rw: false }
    mount { src: "/dev/urandom" dst: "/dev/urandom" is_bind: true rw: false }
    mount { src: "/dev/zero" dst: "/dev/zero" is_bind: true rw: false }
    mount { src: "/var/lib/librechat-tmp" dst: "/tmp" is_bind: true rw: true nosuid: true nodev: true }
    mount { dst: "/proc" fstype: "proc" rw: false }
  '';
  specification = pkgs.writeText "librechat-guest.json" (builtins.toJSON {
    runner = lib.getExe runner;
    mcpProxy = lib.getExe pkgs.mcp-proxy;
    mcpEnvironment = proxyEnvironment;
    mcpConfiguration = pkgs.writeText "librechat-mcp.json" (builtins.toJSON {inherit (cfg) mcpServers;});
    caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    systemctl = lib.getExe' pkgs.systemd "systemctl";
    date = lib.getExe' pkgs.coreutils "date";
    systemdRun = lib.getExe' pkgs.systemd "systemd-run";
    workspace = {
      uid = workspaceUid;
      gid = workspaceGid;
      mkdir = lib.getExe' pkgs.coreutils "mkdir";
      certutil = lib.getExe' pkgs.nss.tools "certutil";
    };
    runnerEnvironment = {
      PATH = lib.makeBinPath [pkgs.bash pkgs.coreutils pkgs.gnutar pkgs.gzip];
      NSJAIL_CONFIG = toString jail;
      SANDBOX_PACKAGES_DIRECTORY = toString packages;
      SANDBOX_SESSION_WORKSPACE_ENABLED = "true";
      SANDBOX_REQUIRE_EGRESS_MANIFEST = "true";
      SANDBOX_EXECUTION_MANIFEST_BODY_HASH_LEGACY_GRACE_SECONDS = "0";
      SANDBOX_DISABLE_NETWORKING = "false";
      SANDBOX_USE_CGROUPV2 = "true";
      EGRESS_GATEWAY_URL = "http://10.0.2.101:3190";
      SANDBOX_MAX_CONCURRENT_JOBS = "1";
      SANDBOX_JOB_UID_BASE = toString workspaceUid;
      SANDBOX_JOB_GID_BASE = toString workspaceGid;
      SANDBOX_LOG_LEVEL = "INFO";
      SANDBOX_OUTPUT_MAX_SIZE = "65536";
      SANDBOX_RUN_TIMEOUT = "300000";
    };
  });
in {
  imports = ["${modulesPath}/profiles/minimal.nix"];

  options.dotfiles.inference.librechat.guest = {
    diagnostics = lib.mkEnableOption "the guest service's diagnostic logging on the console";

    mcpServers = lib.mkOption {
      type = with lib.types; attrsOf (attrsOf anything);
      default = localServers;
      defaultText = lib.literalMD "the guest's MCP servers that have only a stdio form";
      description = "The MCP servers that the guest runs for the conversation.";
    };

    skills = lib.mkOption {
      type = lib.types.package;
      default = pkgs.runCommand "librechat-skills" {} ''
        mkdir "$out"
        cp -RL ${skillTree {skills = guestSkills;}}/. "$out/"
      '';
      defaultText = lib.literalMD "the skills of the guest's features";
      description = "The skills that the guest offers at `/usr/share/agent-skills`.";
    };
  };

  config = {
    system = {
      activationScripts.guestTools.text = ''
        mkdir -p /usr/bin /usr/lib /usr/lib64 /usr/local/bin /usr/share/gh/extensions/gh-stack
        for tool in ${tools}/bin/*; do
          ln -sfn "$tool" "/usr/bin/$(basename "$tool")"
        done
        ln -sfn ${runner}/bin/spec-guard /usr/local/bin/spec-guard
        ln -sfn ${cfg.skills} /usr/share/agent-skills
        ln -sfn ${pkgs.gh-stack}/bin/gh-stack /usr/share/gh/extensions/gh-stack/gh-stack
      '';

      build.librechatImage = let
        rootImage = pkgs.callPackage "${modulesPath}/../lib/make-ext4-fs.nix" {
          storePaths = [config.system.build.toplevel];
          volumeLabel = "nixos";
          populateImageCommands = "mkdir -p files/etc; touch files/etc/NIXOS";
        };
      in
        rootImage.overrideAttrs (old: {
          name = "librechat-guest-image";
          nativeBuildInputs = old.nativeBuildInputs ++ [pkgs.qemu-utils];
          buildCommand =
            old.buildCommand
            + ''
              mv "$out" root.img
              mkdir "$out"

              qemu-img convert -c -f raw -O qcow2 root.img "$out/nixos.qcow2"
              qemu-img resize "$out/nixos.qcow2" 16G
            '';
        });

      build.librechat = {
        image = "${config.system.build.librechatImage}/nixos.qcow2";
        kernel = "${config.system.build.kernel}/${config.system.boot.loader.kernelFile}";
        initrd = "${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile}";
        # The guest opens init from the disk image. QEMU only passes the path text.
        init = builtins.unsafeDiscardStringContext "${config.system.build.toplevel}/init";
        inherit (cfg) skills;
        localMcpServers = lib.attrNames cfg.mcpServers;
      };
    };

    boot = {
      loader.grub.enable = false;
      initrd.availableKernelModules = ["virtio_pci" "virtio_blk" "virtio_net"];
      kernelParams = ["panic=1"];
    };
    fileSystems."/" = {
      device = "/dev/vda";
      fsType = "ext4";
      autoResize = true;
    };
    networking = {
      hostName = "librechat-conversation";
      useDHCP = true;
      usePredictableInterfaceNames = false;
      enableIPv6 = false;
      firewall.allowedTCPPorts = [8080];
      nftables = {
        enable = true;
        tables.librechat-control = {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority filter; policy accept;
              fib daddr type local meta skuid != 0 tcp dport { 2000, 8080, 8081 } reject with tcp reset
            }
          '';
        };
      };
    };
    services.openssh.enable = false;

    nix = {
      registry.nixpkgs.flake = nixpkgs;
      nixPath = ["nixpkgs=${nixpkgs}"];
      settings = {
        experimental-features = ["nix-command" "flakes"];
        max-jobs = 1;
        use-xdg-base-directories = true;
      };
    };

    users = {
      groups.workspace.gid = workspaceGid;
      users.workspace = {
        uid = workspaceUid;
        group = "workspace";
        isSystemUser = true;
        home = "/work";
      };
    };

    environment.etc.gitconfig.text = ''
      [credential "https://github.com"]
        helper = !${pkgs.gh}/bin/gh auth git-credential
    '';
    systemd = {
      tmpfiles.rules = [
        "L+ /mnt/data - - - - /tmp/sandbox/session"
        "d /work 0700 ${toString workspaceUid} ${toString workspaceGid} -"
        "d /var/lib/librechat-tmp 0700 ${toString workspaceUid} ${toString workspaceGid} -"
        "x /tmp/sandbox - - - -"
      ];

      sockets.nix-daemon.requires = ["register-nix-paths.service"];

      services = {
        nix-daemon.environment = lib.filterAttrs (key: _: builtins.elem key ["HTTP_PROXY" "HTTPS_PROXY" "http_proxy" "https_proxy" "NO_PROXY" "no_proxy" "NIX_SSL_CERT_FILE"]) proxyEnvironment;

        register-nix-paths = {
          wantedBy = ["multi-user.target"];
          before = ["nix-daemon.socket" "librechat-guest.service"];
          after = ["local-fs.target"];
          unitConfig = {
            ConditionPathExists = "/nix-path-registration";
            DefaultDependencies = false;
          };
          serviceConfig.Type = "oneshot";
          script = ''
            ${config.nix.package}/bin/nix-store --load-db < /nix-path-registration

            mkdir -p /nix/var/nix/profiles
            ln -sfn "$(readlink -f /run/current-system)" /nix/var/nix/profiles/system
            rm /nix-path-registration
          '';
        };

        librechat-guest = {
          wantedBy = ["multi-user.target"];
          after = ["network.target" "nftables.service" "nix-daemon.socket"];
          requires = ["nftables.service" "nix-daemon.socket"];
          unitConfig.FailureAction = "poweroff-force";
          environment = lib.optionalAttrs cfg.diagnostics {LIBRECHAT_DIAGNOSTICS = "1";};
          serviceConfig =
            {
              ExecStart = "${lib.getExe librechat-guest} guest ${specification}";
              RuntimeDirectory = "librechat-guest";
              RuntimeDirectoryMode = "0755";
              Restart = "no";
              KillMode = "control-group";
              Delegate = true;
            }
            // lib.optionalAttrs cfg.diagnostics {
              StandardOutput = "journal+console";
              StandardError = "journal+console";
            };
        };
      };
    };
  };
}
