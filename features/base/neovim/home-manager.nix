{
  lib,
  pkgs,
  pkgs-unstable,
  config,
  pkgs-stable,
  flakePath,
  inputs,
  system,
  ...
}: let
  lspSpec = import ./lsp.nix {
    inherit pkgs-unstable inputs system;
  };
  toolsSpec = import ./tools.nix {
    inherit pkgs pkgs-stable pkgs-unstable;
  };

  mermaid =
    if pkgs.stdenv.hostPlatform.isDarwin
    then
      pkgs.writeShellScriptBin "mmdc" ''
        export PUPPETEER_EXECUTABLE_PATH=${pkgs.playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-mac-arm64/chrome-headless-shell
        exec ${lib.getExe pkgs.mermaid-cli} "$@"
      ''
    else pkgs.mermaid-cli;

  normaliseLspEntry = packageName: spec: let
    entry =
      if spec == null
      then {}
      else if builtins.isString spec
      then {lsp = spec;}
      else spec;
  in {
    inherit packageName;
    pkg = entry.pkg or pkgs.${packageName};
    lspServers = lib.toList (entry.lsp or packageName);
    masonPackages =
      if entry ? masonPackages
      then lib.toList entry.masonPackages
      else [packageName];
  };

  lspEntries = lib.mapAttrsToList normaliseLspEntry lspSpec;

  nixManagedLspJson = (pkgs.formats.json {}).generate "nix-managed-lsp.json" {
    lsp_servers = lib.unique (lib.concatMap (entry: entry.lspServers) lspEntries);
    mason_packages = lib.unique (
      lib.concatMap (entry: entry.masonPackages) lspEntries
      ++ builtins.attrNames toolsSpec
    );
  };
in {
  imports = [./plugin-specs.nix];

  dotfiles.neovim.plugins.tree-sitter-norg.package =
    pkgs.neovimUtils.grammarToPlugin pkgs.tree-sitter-grammars.tree-sitter-norg;

  programs.neovim = {
    enable = true;
    defaultEditor = true;
    viAlias = true;
    vimAlias = true;

    extraPackages = lib.unique (
      (with pkgs; [
        clang
        ghostscript
        go-jsonnet
        gnumake
        imagemagick
        lua5_1
        luarocks
        mermaid
        nodejs
        tectonic
        tree-sitter
      ])
      ++ map (entry: entry.pkg) lspEntries
      ++ builtins.attrValues toolsSpec
    );

    withPython3 = false;
    withRuby = false;
  };

  xdg = {
    # LazyVim's Svelte extra loads the TypeScript plugin from a fixed path
    # under Mason's package directory. Point that path at the plugin inside
    # the Nix-installed svelte-language-server.
    dataFile."nvim/mason/packages/svelte-language-server/node_modules/typescript-svelte-plugin".source = "${pkgs.svelte-language-server}/lib/node_modules/svelte-language-server/packages/typescript-plugin";

    stateFile = {
      "nvim/lazy-lock.json".source =
        config.lib.file.mkOutOfStoreSymlink "${flakePath}/nvim/lazy-lock.json";
      "nvim/nix-managed-lsp.json".source = nixManagedLspJson;
    };
  };
}
