# The AI harnesses that a skill can be limited to, and the helpers that apply
# a skill's `harnesses` value (see ./skill-type.nix).
{lib}: rec {
  names = [
    "antigravity-cli"
    "claude-code"
    "claude-desktop"
    "codex"
    "copilot-cli"
    "crush"
    "librechat"
    "opencode"
    "pi"
    "vscode"
  ];

  type = lib.types.enum names;

  # Whether a `harnesses` value lets `harness` install the skill.
  permits = harnesses: harness:
    if harnesses ? only
    then lib.elem harness harnesses.only
    else !(lib.elem harness harnesses.except);

  # The skills that `harness` installs.
  allowedFor = harness: lib.filterAttrs (_: skill: permits skill.harnesses harness);

  # The skills that every harness in `readers` installs.
  allowedForAll = readers: lib.filterAttrs (_: skill: lib.all (permits skill.harnesses) readers);
}
