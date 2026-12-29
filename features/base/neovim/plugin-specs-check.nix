{
  lib,
  pkgs,
  ...
}: let
  parser = pkgs.writeTextDir "parser/example.so" "";
  player = pkgs.writeTextDir "lua/player.lua" "return {}";
  fixture = lib.evalModules {
    specialArgs = {inherit pkgs;};
    modules = [
      ./plugin-specs.nix
      {options.xdg.configFile.nvim.source = lib.mkOption {type = lib.types.path;};}
      {dotfiles.neovim.plugins.parser.package = parser;}
      {
        dotfiles.neovim.plugins.player = {
          package = player;
          spec = pkgs.writeText "player.lua" ''
            return function(dir, args)
              return { { dir = dir, opts = args }, { "example/extra" } }
            end
          '';
          args = {
            inherit parser;
            enabled = true;
          };
        };
      }
    ];
  };
in {
  neovim-plugin-specs =
    pkgs.runCommandLocal "neovim-plugin-specs" {
      nativeBuildInputs = [pkgs.neovim-unwrapped];
    } ''
      export HOME="$TMPDIR"
      nvim --headless -u NONE -i NONE -l ${./plugin-specs.test.lua} \
        ${fixture.config.xdg.configFile.nvim.source} ${parser} ${player}
      touch "$out"
    '';
}
