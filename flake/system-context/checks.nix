{
  inputs,
  lib,
}: {pkgs, ...}: let
  home = import ../../lib/home.nix {
    inherit inputs lib;
    featureResolver = {};
  };
  systemArgs = import ../../lib/system.nix {
    inherit inputs lib;
    featureResolver = {};
  };
  systems = ["x86_64-linux" "aarch64-darwin"];
  fixture = inputs.flake-parts.lib.evalFlakeModule {inputs = {};} ({
    flakeContexts,
    withSystem,
    ...
  }: {
    imports = [./arguments.nix];
    inherit systems;
    perSystem = {system, ...}: {
      dotfiles.shared = {
        resource = {
          inherit system;
          value = 42;
        };
        unused = throw "An unused context resource was evaluated.";
      };
    };
    flake.observed = lib.genAttrs systems (system:
      withSystem system ({flakeContext, ...}: let
        hostConfig = {
          inherit system;
          channel = "unstable";
        };
        common = {
          inherit hostConfig;
          hostInventory = {};
          inventoryViews = {};
          modelCatalog = {};
        };
        stable.tag = "stable";
        homeArgs = home.mkHomeSpecialArgs (common
          // {
            pkgs = {};
            pkgs-stable = stable;
            systems = {};
          });
        osArgs = systemArgs.mkSystemSpecialArgs (common
          // {
            username = "fixture";
            channel = {
              inherit stable;
              unstable = {};
            };
          });
        moduleArgs = args: {
          stable = args.pkgs-stable.tag;
          flakeContexts = args ? flakeContext || args ? flakeContexts;
        };
      in {
        names = lib.attrNames flakeContext;
        native = flakeContext.resource;
        home = moduleArgs homeArgs;
        os = moduleArgs osArgs;
        cross = flakeContexts.${lib.findFirst (other: other != system) null systems}.resource;
      }));
  });
  actual = fixture.config.flake.observed;
  linux = {
    system = "x86_64-linux";
    value = 42;
  };
  darwin = {
    system = "aarch64-darwin";
    value = 42;
  };
  # Runtime modules receive the stable package set directly, and no flake
  # context.
  moduleArgs = {
    stable = "stable";
    flakeContexts = false;
  };
  expected = {
    x86_64-linux = {
      names = ["resource" "unused"];
      native = linux;
      home = moduleArgs;
      os = moduleArgs;
      cross = darwin;
    };
    aarch64-darwin = {
      names = ["resource" "unused"];
      native = darwin;
      home = moduleArgs;
      os = moduleArgs;
      cross = linux;
    };
  };
in {
  system-context =
    pkgs.runCommandLocal "system-context" {
      passed = actual == expected;
    } ''
      test "$passed" = 1
      touch "$out"
    '';
}
