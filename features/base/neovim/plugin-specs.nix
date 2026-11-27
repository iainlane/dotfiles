{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (config.dotfiles.neovim) lazyPluginSpecs;
  baseConfig = ../../../nvim;
in {
  options.dotfiles.neovim.lazyPluginSpecs = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = {};
    description = "Lazy.nvim specs from features. Each attribute supplies a Lua file under nvim/lua/plugins.";
  };

  config.xdg.configFile.nvim.source =
    if lazyPluginSpecs == {}
    then baseConfig
    else
      pkgs.symlinkJoin {
        name = "nvim-config";
        paths =
          [baseConfig]
          ++ lib.mapAttrsToList (name: spec: pkgs.writeTextDir "lua/plugins/${name}.lua" spec) lazyPluginSpecs;
      };
}
