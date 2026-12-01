{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.features.ai.t3code = {
    checks = ./checks.nix;
    includes = [(featureResolver.when features.desktop [features.ai.t3code.desktop])];
    homeManager = {
      config,
      hostConfig,
      inputs,
      lib,
      pkgs-unstable,
      ...
    }: {
      options.dotfiles.t3code.desktop = lib.mkEnableOption "the T3 Code desktop application, as well as the `t3` command";

      config.home.packages = [
        (import ./package.nix {
          pkgs =
            pkgs-unstable
            // {
              t3code = pkgs-unstable.t3code.override {
                inherit (inputs.llm-agents.packages.${hostConfig.system}) codex;
              };
            };
          inherit (config.dotfiles.t3code) desktop;
          t3Home = "${config.xdg.configHome}/t3";

          # A session started from the desktop launcher does not source
          # hm-session-vars.sh, so t3code's harnesses would otherwise read
          # their upstream default directories.
          harnessEnvironment =
            lib.getAttrs
            (lib.filter (name: config.home.sessionVariables ? ${name}) ["CLAUDE_CONFIG_DIR" "CODEX_HOME"])
            config.home.sessionVariables;
        })
      ];
    };

    desktop.homeManager.dotfiles.t3code.desktop = true;
  };
}
