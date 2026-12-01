# Evaluates Hermes's inventory module against the composed inventory schema,
# as a host that selects `hermes.agentsview` would.
{schema}: {
  lib,
  pkgs,
  ...
}: let
  host = modules:
    (lib.evalModules {
      class = "inventory";
      specialArgs.hostConfig = {
        name = "bot";
        hostname = "bot";
      };
      modules = [schema ./inventory.nix] ++ modules;
    }).config;

  certificate = ./fixtures/hosts/bot/agentsview-hermes.pem;

  actual =
    (host [
      {
        hermes.secretsFile = "bot/shared.yaml";
        agentsview.publishers.hermes = {
          machine = "custom-bot";
          inherit certificate;
        };
      }
    ]).agentsview.publishers;

  expected = {
    hermes = {
      machine = "custom-bot";
      inherit certificate;
      passwordFile = "agentsview-postgres/custom-bot.yaml";
      secretsFile = "bot/shared.yaml";
      optional = true;
    };
  };
in {
  hermes-agentsview-inventory = assert lib.assertMsg (actual == expected) "Hermes's AgentsView publisher must take its identity and secrets file from the host's inventory, with the host's overrides taking priority.";
    pkgs.runCommandLocal "hermes-agentsview-inventory" {} ''touch "$out"'';
}
