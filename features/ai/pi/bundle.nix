{
  inputs,
  pkgs,
  modelCatalog,
  mcpServers,
  defaultModels ? modelCatalog.defaults,
  accent ? "blue",
  instructions ? (import ../agent-instructions.nix {inherit (pkgs) lib;}),
  skills ?
    (import ../skill-defaults.nix {
      inherit pkgs;
      inherit (pkgs) lib;
    }).skills,
  skillRuntimePackages ? null,
  proseLintEnabled ? true,
  proseLintOwners ? ["iainlane" "underwhelmingperformance"],
  # A file with an OpenAI API key for image generation, read at launch.
  openaiApiKeyFile ? null,
}: let
  inherit (pkgs) lib;
  skillTree = import ../../../lib/ai/skill-tree.nix {inherit pkgs lib;};
  piSkills = (import ../../../lib/ai/harnesses.nix {inherit lib;}).allowedFor "pi" skills;
  runtimePackages =
    if skillRuntimePackages != null
    then skillRuntimePackages
    else pkgs;
  skillPackages = lib.unique (lib.concatMap (skill: skill.runtimeDependencies runtimePackages) (lib.attrValues piSkills));
  filesFor = temporary: let
    files = import ./configuration.nix {
      inherit pkgs inputs modelCatalog defaultModels accent instructions mcpServers proseLintEnabled temporary;
      imageGenerationKey = openaiApiKeyFile != null;
      inherit lib;
    };
  in
    files
    // {
      home.file =
        files.home.file
        // {
          ".pi/agent/skills".source = skillTree {skills = piSkills;};
        };
      xdg.configFile =
        files.xdg.configFile
        // lib.optionalAttrs proseLintEnabled {
          "vale/.vale.ini".source = "${pkgs.prose-lint}/share/prose-lint/vale.ini";
          "prose-lint/config.toml".source = (pkgs.formats.toml {}).generate "prose-lint-config.toml" {owners = proseLintOwners;};
        };
    };
  normalFiles = filesFor false;
  previewFiles = filesFor true;
  render = import ./render-files.nix {inherit inputs pkgs;};
  normalAssets = render normalFiles;
  previewAssets = render previewFiles;
  collections = lib.genAttrs ["extensions" "managed-extensions" "packages" "prompts" "themes" "skills"] (name: "${normalAssets}/.pi/agent/${name}");
  wrapped = pkgs.wrapAgentHarness {
    package = pkgs.pi;
    binName = "pi";
    extraWrapperArgs = [
      "--set"
      "PI_SKIP_VERSION_CHECK"
      "1"
      "--set"
      "PI_TELEMETRY"
      "0"
      "--set"
      "PI_LENS_DISABLE_TOOL_INSTALL"
      "1"
      "--set-default"
      "PI_PERMISSION_AUTO_APPROVE"
      "1"
    ];
  };
  executable = pkgs.writeShellApplication {
    name = "pi";
    runtimeInputs = [pkgs.nodejs pkgs.gh] ++ skillPackages ++ lib.optionals proseLintEnabled [pkgs.prose-lint pkgs.vale pkgs.vale-ls];
    # pi-image-gen reads the key through its settings. Pi's OpenAI provider
    # falls back to OPENAI_API_KEY when there is no ChatGPT login, so the key
    # goes in a variable of its own, which only image generation reads.
    text =
      lib.optionalString (openaiApiKeyFile != null) ''
        if [[ -r ${lib.escapeShellArg openaiApiKeyFile} ]]; then
          PI_IMAGE_GEN_OPENAI_API_KEY="$(< ${lib.escapeShellArg openaiApiKeyFile})"
          export PI_IMAGE_GEN_OPENAI_API_KEY
        fi
      ''
      + ''exec ${lib.getExe wrapped} "$@"'';
  };
  package = pkgs.symlinkJoin {
    name = "pi-configured";
    paths = [executable];
    postBuild = ''
      mkdir -p "$out/share"
      ln -s ${normalAssets} "$out/share/pi"
    '';
    meta.mainProgram = "pi";
  };
  app = import ./temporary.nix {
    inherit pkgs package;
    assets = previewAssets;
  };
in {
  inherit package app normalFiles previewFiles normalAssets previewAssets collections;
}
