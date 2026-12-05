# AI tools

The `ai` feature installs coding assistants with shared [MCP servers],
instructions, skills and language tools.

[MCP servers]: https://modelcontextprotocol.io/

## Feature selection

Add `features.ai` to a host's feature list to install Antigravity CLI, Claude
Code, Codex, Copilot CLI, Crush, OpenCode 2, Pi, t3code and Herdr.

These optional features apply to hosts with `ai`.

| Feature                              | Purpose                                                                                | Included with feature |
| ------------------------------------ | -------------------------------------------------------------------------------------- | --------------------- |
| `ai.claude-desktop`                  | Claude Desktop                                                                         | `desktop`             |
| `ai.claude-code.teamclaude`          | Pool Claude accounts through a local proxy                                             | `home`                |
| `ai.claude-code.teamclaude.frontend` | Add Claude API conversion before TeamClaude                                            | Select explicitly     |
| `ai.cloudflare-mcp`                  | Cloudflare account and documentation servers                                           | `home`                |
| `ai.exa-mcp`                         | Exa search server. Reads its key from `user-exa.yaml` in the host's secrets directory. | Select explicitly     |
| `ai.fastmail-mcp`                    | Fastmail account server, using client OAuth                                            | `home`                |
| `ai.rea`                             | Reverse-engineering tools and workflow                                                 | Select explicitly     |

Tool-specific guides:

- [Claude Code]: managed settings, skills and TeamClaude accounts
- [Codex]: system defaults and user overrides
- [OpenCode]: configuration and TUI plugins
- [Pi]: authentication, commands, permissions and temporary runs
- [Herdr]: workspaces, annotations and server management
- [REA]: reverse-engineering tools and platform support

[Claude Code]: claude-code/README.md
[Codex]: codex/README.md
[OpenCode]: opencode/README.md
[Pi]: pi/README.md
[Herdr]: herdr/README.md
[REA]: rea/README.md

## Shared MCP servers

A feature adds a server through its `mcpServers` class, so every system that
selects the feature gets the server:

```nix
dotfiles.features.example.mcpServers.servers.example = {
  stdio = {
    command = "${pkgs.example}/bin/example-mcp";
    args = ["serve"];
  };
  remote = {
    url = "https://mcp.example.org/mcp";
    auth.header = {
      name = "x-api-key";
      secret = {
        file = "user-example.yaml";
        key = "example_api_key";
      };
    };
  };
};
```

A server has a `stdio` form, a `remote` form, or both. Remote authentication is
`none`, `oauth`, when the client runs the OAuth flow, or `header`, which
specifies a key in a sops file in the consuming host's secrets directory. A host
without that file leaves the server out. `harnesses.only` or `harnesses.except`
limits the harnesses that receive the server.

Harness modules render their servers with `mcpServersFor "<harness>"`, which
uses each server's stdio form when it has one and otherwise its remote form. A
remote server with a header secret runs through `mcp-remote`. For harnesses that
use `mcpServersFor`, set `inventoryModule.ai.mcpServers.exclude.<harness>` on a
host to omit individual servers. Home Manager also applies
`dotfiles.ai.harnesses.<harness>.mcpServers.exclude` for the harnesses that it
configures. The servers from mcp-servers-nix are defined in
`lib/ai/mcp-server-definitions.nix`, and `ai.mcp` contributes them.

MCP servers use packages from unstable on both stable and unstable hosts.
Language tools and wrappers follow the host's channel. Harness packages come
from the `llm-agents` input.

## Instructions, output styles and skills

Edit shared instructions under `instructions/`. Harnesses receive `AGENTS.md`
first, followed by the other Markdown files in lexicographic order. Claude
Code-specific instructions go under `instructions/claude-code/`; a file there
replaces the shared file with the same filename for Claude Code.

The default output style is `plain-technical-prose`. Add styles as Markdown
files with `name` and `description` frontmatter under `output-style/`. Each
style is also available as a skill for changing style during a session.

Shared skills are installed under `~/.agents/skills`. A feature adds a skill
through its `agentSkills` class, so every system that selects the feature gets
the skill:

```nix
dotfiles.features.example.agentSkills.skills.example = {
  source.path = ./example-skill;
  runtimeDependencies = pkgs: [pkgs.jq];
};
```

A skill's `source` is one of three forms:

- `path`: a directory with `SKILL.md` at its top. The `name` in `SKILL.md` must
  match the key.
- `collection`: a directory of skill directories, each keeping its own name.
- `inline`: a skill defined in Nix with `frontmatter` and `body`. The
  definitions under `skills/` are examples.

`harnesses.only` or `harnesses.except` limits the harnesses that install the
skill. `runtimeDependencies` chooses packages from the consumer's package set,
and each consumer installs them where the skill runs. Conflicting definitions
with the same skill name fail the build.

Each harness declares the directories that it reads in
`dotfiles.ai.harnesses.<name>.skills`. `globalDirectory` defaults to
`dotfiles.ai.globalSkillDirectory`, which is `~/.agents/skills`, and harnesses
that specify the same directory share it. A shared directory contains the skills
that all of its readers are allowed. A harness's `localDirectory` contains the
rest of the skills that it is allowed, so no harness reads a skill twice.
`exclude` lists skill keys that the harness must not receive. Evaluation fails
when a harness has local skills but no local directory, when a directory is both
shared and local, and when two harnesses use the same local directory.

## Prose linting

Every harness receives `prose-lint`, Vale and the Vale language server. See the
[prose-lint guide] for commands and repository-specific rule overrides.

Portable rules apply everywhere. House rules report errors in repositories owned
by an account in `dotfiles.ai.proseLint.owners` and warnings elsewhere;
ownership is determined from Git remotes. Set
`dotfiles.ai.proseLint.enable = false` to disable this tooling.

[prose-lint guide]: ../../pkgs/prose-lint/README.md

## Adding a harness

1. Create `<harness>/default.nix` and register `dotfiles.features.ai.<harness>`
   with its Home Manager or system modules.
2. Add the harness's name to `lib/ai/harnesses.nix`, and render its servers with
   `mcpServersFor "<harness>"`. Home Manager modules also receive `instructions`
   and `outputStyles` arguments. Declare the harness's skill directories in
   `dotfiles.ai.harnesses.<harness>.skills`. Use `pkgs.wrapAgentHarness` when
   the executable needs shared language tools.
3. Import the directory from `default.nix`. Add the child to
   `dotfiles.features.ai.includes` only if it should be installed by default.
4. Document tool-specific configuration in `<harness>/README.md` and run
   `./just check` from the repository root.

AI integrations use Home Manager modules from unstable on both host channels.
Keep channel compatibility code in `unstable-hm-modules.nix` and `lib/home.nix`.
