{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.features.ai.t3code = {
    checks = ./checks.nix;
    homeManager = {
      config,
      hostConfig,
      inputs,
      pkgs-unstable,
      ...
    }: {
      home.packages = [
        (import ./package.nix {
          pkgs =
            pkgs-unstable
            // {
              t3code = pkgs-unstable.t3code.override {
                inherit (inputs.llm-agents-codex.packages.${hostConfig.system}) codex;
              };
            };
          desktop = featureResolver.hasFeature hostConfig features.desktop;
          t3Home = "${config.xdg.configHome}/t3";
        })
      ];
    };
  };
}
