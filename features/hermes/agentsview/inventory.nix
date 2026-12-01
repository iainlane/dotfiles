{
  hostConfig,
  config,
  lib,
  ...
}: {
  agentsview.publishers.hermes = {
    machine = lib.mkDefault "${hostConfig.name}-hermes";
    secretsFile = lib.mkDefault config.hermes.secretsFile;
    optional = true;
  };
}
