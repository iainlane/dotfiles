# The language servers, formatters and linters that the AI harnesses can run,
# and the wrapper that puts them on a harness's PATH.
{pkgs}: let
  inherit (pkgs) lib;

  ytDlpWithNode = (pkgs.yt-dlp.override {jsRuntime = pkgs.nodejs_24;}).overrideAttrs (previous: {
    makeWrapperArgs =
      (previous.makeWrapperArgs or [])
      ++ [
        "--add-flag"
        "--no-js-runtimes"
        "--add-flag"
        "--js-runtimes"
        "--add-flag"
        "node"
      ];
  });

  # These language servers, formatters and linters go on the PATH of the AI
  # tools that can use project diagnostics, and nowhere else.
  packages = with pkgs; [
    alejandra
    bash-language-server
    clang-tools # provides clangd
    deadnix
    ffmpeg
    gopls
    lua-language-server
    marksman
    nixd
    typescript-language-server
    pyright
    rust-analyzer
    shellcheck
    shfmt
    statix
    taplo
    yaml-language-server
    ytDlpWithNode
  ];
in {
  inherit packages;

  # Wrap an AI tool so the shared tools are on its PATH. The result contains
  # everything from the package, keeps its `pname`, `version`, `meta` and
  # `passthru`, and puts the unwrapped package under `passthru.unwrapped`.
  wrap = {
    package,
    binName,
    extraWrapperArgs ? [],
  }:
    pkgs.symlinkJoin {
      inherit (package) pname version meta;
      paths = [package];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram "$out/bin/${binName}" \
          --prefix PATH : ${lib.makeBinPath packages} \
          ${lib.escapeShellArgs extraWrapperArgs}
      '';
      passthru =
        (package.passthru or {})
        // {
          unwrapped = package;
        };
    };
}
