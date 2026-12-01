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
        })
      ];
    };

    desktop.homeManager.dotfiles.t3code.desktop = true;
  };
}
