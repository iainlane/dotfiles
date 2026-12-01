# Checks that a host with Herdr installs Herdr's skill in the shared skill
# directory, and that the LibreChat guest, whose features do not include
# Herdr, does not receive it.
{
  featureResolver,
  features,
  guest,
}: {
  inputs,
  lib,
  pkgs,
  system,
  ...
}: let
  inherit (import ../../../lib/ai/agent-resources.nix {inherit lib featureResolver;}) evalAgentSkills;
  harnesses = import ../../../lib/ai/harnesses.nix {inherit lib;};

  skillsFor = {
    os,
    name,
    selection,
    excludes ? [],
  }:
    (evalAgentSkills {
      context = featureResolver.contextFor {
        inherit system os;
        channel = "unstable";
      };
      inherit name excludes;
      features = selection;
      specialArgs = {
        inherit inputs pkgs system;
        pkgs-unstable = pkgs;
      };
    }).skills;

  hostSkills = skillsFor {
    os = "generic-linux";
    name = "herdr-fixture";
    selection = [features.ai features.ai.herdr];
  };

  guestSkills = skillsFor {
    inherit (guest) os excludes;
    name = "librechat-guest";
    selection = guest.features;
  };

  placement = import ../../../lib/ai/skill-placement.nix {inherit lib;} {
    skills = hostSkills;
    readers.codex = {
      globalDirectory = "/global";
      localDirectory = "/codex";
      exclude = [];
    };
  };

  actual = {
    host = placement.global."/global" ? herdr;
    guest = harnesses.allowedFor "librechat" guestSkills ? herdr;
  };
in {
  herdr-skill = assert lib.assertMsg (actual
    == {
      host = true;
      guest = false;
    }) "Herdr's skill must reach the shared directory of a Herdr host, and must not reach the LibreChat guest.";
    pkgs.runCommandLocal "herdr-skill" {} ''touch "$out"'';
}
