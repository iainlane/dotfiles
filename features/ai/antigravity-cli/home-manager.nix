# Configure the Antigravity CLI home-manager module with the shared MCP servers
# and skills.
#
# The module exposes the MCP servers through its own `mcpServers` option and
# writes them to `~/.gemini/config/mcp_config.json`, so we hand it the shared
# set directly.
#
# The CLI rewrites `~/.gemini/antigravity-cli/settings.json` on every launch, so
# it cannot live as a read-only store symlink: the first-run wizard, and every
# later settings write, fail with a permission error. It also has no managed or
# system settings layer to supply values through. Instead an activation step
# deep-merges the Nix-managed keys over the live, writable file, so Nix stays
# authoritative for those keys while the CLI keeps ownership at runtime.
{
  pkgs,
  config,
  defaultModels,
  inputs,
  instructions,
  lib,
  mcpServersFor,
  system,
  ...
}: let
  wrappedAntigravity = pkgs.wrapAgentHarness {
    package = inputs.llm-agents.packages.${system}.antigravity-cli;
    binName = "agy";
  };

  # The keys that the CLI persists in `settings.json`. The model is stored as its
  # display-name string, the same value shown in `agy models` and the `/model`
  # picker. `onboardingComplete` and `securityAgreed` skip the first-run wizard
  # that otherwise blocks at the welcome screen, and `enableTelemetry = false`
  # declines interaction-data collection.
  managedSettings = {
    colorScheme = "terminal";
    model = defaultModels.google;
    onboardingComplete = true;
    securityAgreed = true;
    enableTelemetry = false;
    context.fileName = map (n: "${n}.md") (lib.attrNames instructions.files);
  };

  managedSettingsFile = (pkgs.formats.json {}).generate "antigravity-cli-settings.json" managedSettings;

  settingsPath = "${config.home.homeDirectory}/.gemini/antigravity-cli/settings.json";

  jq = lib.getExe pkgs.jq;
in {
  config = {
    programs.antigravity-cli = {
      enable = true;
      package = wrappedAntigravity;

      mcpServers = mcpServersFor "antigravity-cli";

      # Shared instructions as separate context files.
      context = instructions.files;
    };

    # The CLI reads its own skills from `~/.gemini/config/skills`, as well
    # as the shared directory. The Home Manager module's `skills` option still
    # writes the legacy `~/.gemini/antigravity-cli/skills`, which the CLI moves
    # to the new path and replaces with a symlink on its first launch.
    dotfiles.ai.harnesses.antigravity-cli.skills = {
      localDirectory = "${config.home.homeDirectory}/.gemini/config/skills";

      # The CLI hides a skill from its slash commands when its frontmatter
      # sets `disable-slash-command`, not `user-invocable`.
      render = skill: {
        frontmatter = lib.optionalAttrs (!skill.frontmatter.user-invocable) {
          disable-slash-command = true;
        };
      };
    };

    home.activation.antigravityCliSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      settingsFile=${lib.escapeShellArg settingsPath}

      $DRY_RUN_CMD mkdir -p "$(dirname "$settingsFile")"

      # Replace any read-only store symlink left by an earlier generation.
      if [ -L "$settingsFile" ]; then
        $DRY_RUN_CMD rm -f "$settingsFile"
      fi

      if [ -f "$settingsFile" ] && ${jq} -e . "$settingsFile" >/dev/null 2>&1; then
        $DRY_RUN_CMD ${lib.getExe pkgs.bash} -c \
          "${jq} -s '.[0] * .[1]' \"$settingsFile\" ${managedSettingsFile} > \"$settingsFile.hm-new\" && mv \"$settingsFile.hm-new\" \"$settingsFile\""
      else
        $DRY_RUN_CMD cp ${managedSettingsFile} "$settingsFile"
      fi

      $DRY_RUN_CMD chmod u+w "$settingsFile"
    '';
  };
}
