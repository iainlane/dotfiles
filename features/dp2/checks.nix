{
  features,
  featureResolver,
}: {
  hostConfig,
  systemConfig,
  homeConfig,
}: {pkgs, ...}: let
  inherit (pkgs) lib;
  mkAssertionCheck = import ../../lib/assertion-check.nix {inherit lib pkgs;};
  cfg = systemConfig.services.dp2;
  selects = featureResolver.hasFeature hostConfig;
  shell = homeConfig.dconf.settings."org/gnome/shell" or {};
  enabledExtensions = map (extension: extension.value or extension) (shell.enabled-extensions.value or []);

  actual = {
    service = cfg.enable;
    cache = lib.elem "https://cupboard.supply/t/dp2" systemConfig.nix.settings.substituters;
    extensionInstalled = cfg.installGnomeExtension;
    extensionEnabled = lib.elem cfg.extensionPackage.extensionUuid enabledExtensions;
    migraphx = cfg.executionProviders.migraphx.enable;
  };

  expected = {
    service = true;
    cache = true;
    extensionInstalled = selects features.desktop.gnome;
    extensionEnabled = selects features.desktop.gnome;
    migraphx = selects features.dp2.migraphx;
  };
in {
  "host-evaluation-dp2-${hostConfig.name}" = mkAssertionCheck {
    name = "dp2-${hostConfig.name}";
    assertions = [
      {
        assertion = actual == expected;
        message = "${hostConfig.name} configures dp2 as ${builtins.toJSON actual}, and its features require ${builtins.toJSON expected}.";
      }
    ];
  };
}
