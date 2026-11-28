{pkgs}: let
  inherit (pkgs) lib;
in {
  programs = {
    actionlint.enable = true;
    alejandra.enable = true;
    deadnix.enable = true;
    # Markdown is linted by the custom `markdownlint` formatter below.
    mdformat.enable = false;
    nixf-diagnose = {
      enable = true;
      variableLookup = true;
    };
    rustfmt = {
      enable = true;
      package = pkgs.fenix.complete.rustfmt;
    };
    shellcheck = {
      enable = true;
      severity = "style";
      external-sources = true;
      source-path = "SCRIPTDIR";
    };
    shfmt = {
      enable = true;
      indent_size = null;
      simplify = false;
    };
    statix.enable = true;
    stylua.enable = true;
    oxfmt.enable = true;
    zizmor.enable = true;
  };

  projectRootFile = "flake.nix";

  settings = {
    excludes = ["**/lazy-lock.json"];

    formatter = {
      oxfmt = {
        includes = ["*.mts" "*.cts"];
        excludes = ["**/package-lock.json" "**/pnpm-lock.yaml"];
      };

      rustfmt.includes = lib.mkForce ["pkgs/agent-vault/**/*.rs"];

      shfmt.includes = ["*.zsh"];

      zizmor.options = ["--persona" "pedantic"];

      markdownlint = {
        command = lib.getExe pkgs.markdownlint-cli2;
        options = ["--fix" "--"];
        includes = ["*.md"];
      };

      # Strict Lua linting. Globals are limited to known Neovim/LazyVim runtime
      # symbols that are intentionally available at runtime.
      luacheck = {
        command = lib.getExe pkgs.luaPackages.luacheck;
        options = [
          "--globals"
          "vim"
          "LazyVim"
          "Snacks"
          "--no-max-line-length"
          "--"
        ];
        includes = ["*.lua"];
      };

      zsh-lint = {
        command = lib.getExe pkgs.zsh-lint;
        includes = ["*.zsh"];
      };
    };
  };
}
