# Archives that a service on this host uploads under its own identity, as
# declared in the host's `agentsview.publishers` inventory. A feature that
# runs the service reads `dotfiles.agentsview.publishers.<name>` for its
# readiness and its environment file.
{
  dotfiles.features.agentsview.publishers.systemManager = ./system-manager.nix;
}
