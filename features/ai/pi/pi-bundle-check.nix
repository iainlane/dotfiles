{modelCatalog}: {
  inputs,
  pkgs,
  ...
}: let
  inherit (pkgs) lib;
  bundle = import ./bundle.nix {
    inherit inputs pkgs modelCatalog;
    mcpServers = {};
  };
  renderFor = source:
    import ./render-files.nix {
      pkgs = {
        path = source;
        lib.trivial.release = "26.11";
      };
      inputs = {
        nixpkgs-stable = {
          outPath = "/stable";
          lib.trivial.release = "26.11";
        };
        home-manager-stable.lib.homeManagerConfiguration = _: {config.home-files = "stable";};
        home-manager.lib.homeManagerConfiguration = _: {config.home-files = "unstable";};
      };
    } {};
  lensConfig = builtins.fromJSON (builtins.unsafeDiscardStringContext bundle.normalFiles.home.file.".pi-lens/config.json".text);
  sharedSkills = lib.evalModules {
    specialArgs.pkgs-unstable = pkgs;
    modules = [
      ../../../lib/ai/skill-registry.nix
      ../shared-skills.nix
      {skills.plain-technical-prose.source.inline.frontmatter.disable-model-invocation = true;}
    ];
  };
  probe = pkgs.writeShellScriptBin "pi" ''
    exec ${pkgs.python3}/bin/python ${./test/launcher.py} --probe "$@"
  '';
  launcher = import ./temporary.nix {
    inherit pkgs;
    package = probe;
    assets = bundle.previewAssets;
  };
in {
  pi-configured-launcher =
    assert sharedSkills.config.skills.plain-technical-prose.source.inline.frontmatter.disable-model-invocation;
    assert lensConfig.lsp.serverOverrides.nix.command
    == [
      (lib.getExe pkgs.nixd)
      "--nixpkgs-expr=import ${inputs.nixpkgs.outPath} {}"
      ''--nixos-options-expr=(import ${inputs.nixpkgs.outPath}/nixos/lib/eval-config.nix { system = "${pkgs.stdenv.hostPlatform.parsed.cpu.name}-linux"; modules = []; }).options''
    ];
    assert !lensConfig.ui.compactLspStatus;
    assert map renderFor ["/stable" "/unstable"] == ["stable" "unstable"];
      pkgs.runCommandLocal "pi-configured-launcher" {} ''
        ${pkgs.python3}/bin/python ${./test/launcher.py} ${lib.getExe launcher} ${bundle.previewAssets} ${bundle.normalAssets}
        touch "$out"
      '';
}
