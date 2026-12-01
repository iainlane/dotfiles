{config, ...}: {
  dotfiles.features.work.claude-managed-settings = {
    # This child configures `dotfiles.claudeCode.managedSettings`, declared by
    # `ai.claude-code`. `work` does not include this child, so a host can
    # select it on its own; it therefore includes `ai` itself.
    includes = [config.dotfiles.features.ai];

    system = ./system.nix;
  };
}
