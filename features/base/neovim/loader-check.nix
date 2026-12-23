{pkgs, ...}: let
  configWith = value: pkgs.writeTextDir "lua/example.lua" ''return "${value}"'';
  old = configWith "old";
  new = configWith "new";
in {
  neovim-loader-cache =
    pkgs.runCommandLocal "neovim-loader-cache" {
      nativeBuildInputs = [pkgs.neovim-unwrapped];
    } ''
      export HOME="$TMPDIR" XDG_CONFIG_HOME="$TMPDIR/config"
      mkdir "$XDG_CONFIG_HOME"
      ln -s ${old} "$XDG_CONFIG_HOME/nvim"

      nvim --headless -u NONE -i NONE -l ${./loader.test.lua} \
        ${../../../nvim/lua/config/loader.lua} ${old} ${new}
      touch "$out"
    '';
}
