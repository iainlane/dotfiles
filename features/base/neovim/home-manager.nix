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

  programs.neovim = {
    enable = true;
    defaultEditor = true;
    viAlias = true;
    vimAlias = true;
    # nixpkgs-unstable's neovim renamed its desktop file to
    # org.neovim.nvim.desktop, but the stable wrapNeovimUnstable that
    # home-manager wraps this with still removes and substitutes
    # nvim.desktop. Restore the old name alongside the new one until
    # stable catches up.
    package = pkgs-unstable.neovim-unwrapped.overrideAttrs (old: {
      postInstall =
        (old.postInstall or "")
        + ''
          ln -s org.neovim.nvim.desktop $out/share/applications/nvim.desktop
        '';
    });

    extraPackages = lib.unique (
      (with pkgs; [
        clang
        go-jsonnet
        gnumake
        lua5_1
        luarocks
        nodejs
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
