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
  pi-configured-launcher = assert sharedSkills.config.skills.plain-technical-prose.source.inline.frontmatter.disable-model-invocation;
  assert lensConfig.lsp.serverOverrides.nix.command
  == [
    (lib.getExe pkgs.nixd)
    "--nixpkgs-expr=import ${inputs.nixpkgs.outPath} {}"
    ''--nixos-options-expr=(import ${inputs.nixpkgs.outPath}/nixos/lib/eval-config.nix { system = "${pkgs.stdenv.hostPlatform.parsed.cpu.name}-linux"; modules = []; }).options''
  ];
  assert !lensConfig.ui.compactLspStatus;
    pkgs.runCommandLocal "pi-configured-launcher" {} ''
      ${pkgs.python3}/bin/python ${./test/launcher.py} ${lib.getExe launcher} ${bundle.previewAssets} ${bundle.normalAssets}
      touch "$out"
    '';
}
