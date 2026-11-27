{
  fetchFromGitea,
  lib,
  neovim-unwrapped,
  runCommandLocal,
  updaters,
  vimUtils,
}: let
  package = vimUtils.buildVimPlugin {
    pname = "tidal-nvim";
    version = "0-unstable-2026-09-27";

    src = fetchFromGitea {
      domain = "codeberg.org";
      owner = "MrReason";
      repo = "tidal.nvim";
      rev = "b9233c1208e3e7e632d767efa94c7f7606245a55";
      hash = "sha256-abvmMn8pi/bQS/EeB653K+IZyMFjGEuDkhc4tVIMdcY=";
    };

    postPatch = ''
      substituteInPlace lua/tidal/repl/repl.lua \
        --replace-fail $'\n  vim.notify("[tidal] " .. self.opts.cmd .. " started (pipe mode)", vim.log.levels.INFO)\n' ""
    '';

    nvimRequireCheck = "tidal";

    passthru = {
      updateScript = updaters.mkNixUpdateUpdater {
        attr = "tidal-nvim";
        extraFlags = ["--version=branch=develop"];
      };
      tests.compatibility =
        runCommandLocal "tidal-nvim-compatibility" {
          nativeBuildInputs = [neovim-unwrapped];
        } ''
          export HOME="$TMPDIR"
          nvim --headless -u NONE -i NONE -l ${./compatibility.test.lua} ${package}
          touch "$out"
        '';
    };

    meta = {
      description = "Neovim plugin for live coding with TidalCycles";
      homepage = "https://codeberg.org/MrReason/tidal.nvim";
      license = lib.licenses.mit;
    };
  };
in
  package
