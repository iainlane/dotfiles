# The personal machines' Home Manager configuration.
#
# The `debian` child configures the Debian, Ubuntu and GNOME project
# directories on generic-linux hosts.
{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
  inherit (featureResolver) when;
  children = features.home;
in {
  imports = [
    ./debian
  ];

  dotfiles.features.home = {
    includes =
      [
        (when features.ai [
          features.ai.claude-code.teamclaude
          features.ai.cloudflare-mcp
          features.ai.fastmail-mcp
        ])
        features.base.ssh.hosts
        features.git
        features.rustel
        features.tidal
      ]
      ++ [
        (featureResolver.when featureResolver.isGenericLinux [children.debian])
      ];

    homeManager = ./home-manager.nix;
  };
}
