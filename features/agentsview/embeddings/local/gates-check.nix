{
  features,
  featureResolver,
}: {
  pkgs,
  lib,
  ...
}: let
  gateCases = [
    {
      features = [features.agentsview];
      enabled = false;
    }
    {
      features = [features.agentsview features.inference.acceleration.vulkan];
      enabled = true;
    }
    {
      features = [features.agentsview features.inference.acceleration.vulkan.integrated];
      enabled = true;
    }
    {
      features = [features.inference.acceleration.vulkan];
      enabled = false;
    }
    {
      features = [features.agentsview features.inference.acceleration.vulkan];
      excludes = [features.agentsview.embeddings.local];
      enabled = false;
    }
    {
      features = [features.agentsview features.agentsview.embeddings.local];
      enabled = true;
    }
    {
      features = [features.agentsview features.inference.acceleration.metal];
      os = "darwin";
      enabled = true;
    }
    {
      features = [features.agentsview features.inference.acceleration.metal];
      os = "darwin";
      excludes = [features.agentsview.embeddings.local];
      enabled = false;
    }
  ];

  gatePasses =
    lib.all (test: let
      names = featureResolver.featureNames {
        inherit (test) features;
        excludes = test.excludes or [];
        context = featureResolver.contextFor {
          os = test.os or "nixos";
          system =
            if (test.os or "nixos") == "darwin"
            then "aarch64-darwin"
            else "x86_64-linux";
          channel = "unstable";
        };
      };
    in
      lib.elem features.agentsview.embeddings.local.name names == test.enabled)
    gateCases;
in {
  embedding-feature-selection = assert gatePasses; pkgs.runCommandLocal "embedding-feature-selection" {} "touch $out";
}
