{
  config,
  lib,
  pkgs,
  ...
}: let
  toLua = lib.generators.toLua {};

  plugin = lib.types.submodule {
    options = {
      package = lib.mkOption {
        type = lib.types.package;
        description = "The package that provides the plugin directory for Lazy.nvim.";
      };

      spec = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          A Lua file that returns a function. The function receives the plugin
          directory and `args` and returns a Lazy.nvim spec or a list of specs.
          If omitted, Lazy.nvim loads the plugin at startup.
        '';
      };

      args = lib.mkOption {
        type = lib.types.attrsOf (pkgs.formats.lua {}).type;
        default = {};
        description = "Arguments to pass to the Lua function in `spec`.";
      };
    };
  };

  render = name: {
    package,
    spec,
    args,
    ...
  }:
    assert lib.assertMsg (spec != null || args == {}) "dotfiles.neovim.plugins.${name}.args requires a spec";
      if spec == null
      then {
        inherit name;
        dir = package;
        lazy = false;
      }
      else lib.generators.mkLuaInline "dofile(${toLua spec})(${toLua package}, ${toLua args})";

  specs = lib.mapAttrsToList render config.dotfiles.neovim.plugins;
in {
  options.dotfiles.neovim.plugins = lib.mkOption {
    type = lib.types.attrsOf plugin;
    default = {};
    description = "Neovim plugins supplied by Nix, keyed by plugin name.";
  };

  config.xdg.configFile.nvim.source = pkgs.buildEnv {
    name = "nvim-config";
    paths = [
      ../../../nvim
      (pkgs.writeTextDir "lua/plugins/nix-plugins.lua" "return ${toLua specs}")
    ];
  };
}
