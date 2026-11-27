{
  lib,
  pkgs,
  ...
}: {
  rustel-neovim-integration =
    pkgs.runCommandLocal "rustel-neovim-integration" {
      nativeBuildInputs = [pkgs.neovim-unwrapped];
    } ''
      export HOME="$TMPDIR"
      nvim --headless -u NONE -i NONE -l ${./neovim.test.lua} \
        ${./neovim.lua} ${pkgs.rustel-neovim} ${lib.getExe pkgs.rustel}
      touch "$out"
    '';
}
