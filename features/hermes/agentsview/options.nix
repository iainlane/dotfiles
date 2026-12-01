{
  config,
  lib,
  ...
}: {
  options.dotfiles.hermes.agentsview = {
    secretsFile = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = config.dotfiles.agentsview.publishers.hermes.secretsFile;
      description = "Path, relative to the `secrets` input, of the sops file containing the AgentsView client key.";
    };
    interval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 900;
      description = ''
        Seconds between the AgentsView watcher's periodic full pushes. The
        watcher also pushes shortly after a session file changes, so this
        only bounds how stale the archive can get when a change is missed.
      '';
    };
  };
}
