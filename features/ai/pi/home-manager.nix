{
  pkgs,
  lib,
  config,
  defaultModels,
  inputs,
  instructions,
  mcpServersFor,
  modelCatalog,
  pkgs-unstable,
  skillRuntimePackages ? null,
  ...
}: let
  permissionConfig = import ./permission-config.nix {inherit pkgs;};
  defaults = import ../skill-defaults.nix {
    inherit (pkgs) lib;
    pkgs = pkgs-unstable;
  };
  bundle = import ./bundle.nix {
    inherit pkgs inputs defaultModels instructions modelCatalog skillRuntimePackages;
    accent = config.catppuccin.accent;
    mcpServers = mcpServersFor "pi";
    proseLintEnabled = config.dotfiles.ai.proseLint.enable;
    inherit (config.dotfiles.ai.pi) openaiApiKeyFile;
    proseLintOwners = config.dotfiles.ai.proseLint.owners or ["iainlane" "underwhelmingperformance"];
    skills = config.dotfiles.ai.skills or defaults.skills;
  };
  isCollection = path: builtins.any (name: path == ".pi/agent/${name}" || pkgs.lib.hasPrefix ".pi/agent/${name}/" path) (builtins.attrNames bundle.collections);
  rootFiles = pkgs.lib.filterAttrs (path: _: !isCollection path) bundle.normalFiles.home.file;

  # The shared skills module links Pi's skills, so that a skill in the shared
  # directory is not linked here as well.
  collectionFiles =
    pkgs.lib.mapAttrs' (name: source:
      pkgs.lib.nameValuePair ".pi/agent/${name}" {
        inherit source;
        recursive = true;
        ignorelinks = true;
      })
    (removeAttrs bundle.collections ["skills"]);
in {
  options.dotfiles.ai.pi.openaiApiKeyFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "A file with an OpenAI API key for Pi's image generation. Only Pi reads it. Null leaves image generation unconfigured.";
  };

  config = {
    dotfiles.ai.harnesses.pi.skills.localDirectory = "${config.home.homeDirectory}/.pi/agent/skills";

    inherit (bundle.normalFiles) xdg;
    home = {
      packages = [bundle.package];
      activation.piPermissionConfig = lib.hm.dag.entryAfter ["linkGeneration"] ''
        previousConfig=
        if [[ -n "''${oldGenPath:-}" ]]; then
          previousConfig="$oldGenPath/home-files/.pi/agent/extensions/pi-permission-system/config.json"
        fi
        run ${lib.getExe permissionConfig} \
          "$HOME/.pi/agent/extensions/pi-permission-system/config.json" "$previousConfig"
      '';

      file = rootFiles // collectionFiles;
    };
  };
}
