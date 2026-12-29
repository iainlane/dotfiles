# Dotfiles

My dotfiles.

These are managed using [Nix].

[Nix]: https://nixos.org

## Terms

- `system` is used for machine-level Nix configuration (OS services, system
  packages, platform settings).
- `home` is used for user-level [Home Manager] configuration (shell, editor,
  per-user tools).
- `direnv` is used for directory-specific development shells. For example, when
  `cd`-ing into `~/code/myproject`, a `direnv` shell can be loaded with a `go`
  toolchain that is otherwise not on the `PATH`.

[Home Manager]: https://nix-community.github.io/home-manager/

## Structure

The flake is composed of _hosts_ and _features_. A feature covers one concern,
such as the shell or the desktop: it contributes configuration for that concern
to each module system that builds a host (NixOS, nix-darwin, system-manager and
Home Manager), and it can include other features. A host lists its top-level
features, and the resolver follows their includes.

For host composition, inventory and output collection, see the [architecture].

[architecture]: docs/architecture.md

### Features

Every feature lives in one directory under `features/` and registers itself
under `dotfiles.features.<name>`. Discovery loads each immediate child
directory's `default.nix`.

Features configure concerns that hosts can select. Children use direct paths
such as `features.base.zsh`. A child applies only when a host or another feature
includes it. Bonington lists `features.work.claude-managed-settings` explicitly
because `work` does not include that child.

Features can export independent checks through `checks` and select themselves in
`dotfiles.flakeSystem.includes`. Framework modules under `flake/` own
composition, host assembly, package discovery and other flake integration. Their
checks and outputs use native flake-parts options beside their code.

Host-facing features include:

- `base`: Core cross-platform CLI tooling and shell/editor configuration.
  Children: `zsh`, `neovim`, `gh`, `ssh`, `starship`, `cli-tools`, `catppuccin`,
  `motd`, `scripts`, `nix`, `sudo`, and per OS `openssh`, `restic`,
  `system-manager-shell`, `homebrew` and `macos-defaults`.
- `desktop`: GUI and desktop tooling. Children: the terminals, the editors,
  `chrome`, `fonts`, `gpg-agent`, and per OS `gnome`, `usbguard`, `plymouth`,
  `console`, `tailscale`, `wine` and the rest.
- `development`: Personal development project shells and language toolchains.
  Children: `debuginfod`, `orbstack`.
- `work`: Work-specific project shells, identity defaults, and tooling.
  Children: `falcon`, `kolide`, `claude-managed-settings`.
- `home`: Personal identity. On hosts with `ai` it adds TeamClaude and the
  Cloudflare MCP servers, and on non-NixOS Linux it adds the `debian` child with
  the Debian, Ubuntu and GNOME project directories.
- `ai`: The shared MCP servers, skills and instructions, with one child per
  harness (`claude-code`, `codex`, `pi`, `opencode`, ...), plus
  `claude-desktop`, `cloudflare-mcp` and `claude-code.teamclaude`, which other
  features list.
- `git`: Git defaults, aliases, signing, and ignore behaviour.
- `cloud`: Cloud SDK and CLI packages (AWS, Azure, GCP).
- `containers`: Linux rootless container prerequisites (`newuidmap`/`newgidmap`
  wrappers and nodocker marker).
- `network`: The systemd-networkd links of a system-manager host, and the LAN
  address that other features bind published container ports to.
- `inference`: Local inference through `ollama` and the LibreChat integration.
- `dp2`: The Depth Camera virtual camera on NixOS, with its settings application
  and its binary cache. A host with `desktop.gnome` also gets the GNOME Shell
  extension. Child: `migraphx`, the AMD GPU runtime.
- `nixbuild-builder`: nixbuild.net remote build configuration, including
  build-machine registration and cross-architecture build support.
- `nixbuild`: nixbuild.net SSH aliases and credentials for remote-store access
  and optional account administration.
- `agentsview` and `agentsview-server`: the archive of agent sessions on a
  machine that runs agents, and the shared database behind it.
- `hermes`: the containerised Hermes agent and its messaging, archive, webhook,
  MCP, identity, and backup children. See the [Hermes operator notes].
- `adsb`, `caddy`, `dex`, `hermes`, `matrix`, `unifi`: the services on ancaster.

[Hermes operator notes]: docs/hermes.md

The Neovim configuration is `nvim/` at the repository root, which `base.neovim`
installs.

### Hosts

Hosts represent machines. A host record defines OS/architecture, the host's
features, and any configuration that applies to this host alone. Each file under
`hosts/` is a flake-parts module that sets `dotfiles.hosts.<name>`:

```nix
{config, ...}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.hosts.example = {
    hostname = "hostname.example.com";
    os = "generic-linux";
    arch = "x86_64";
    motd = "Welcome to example";
    features = [
      features.base
      features.desktop
      features.development
      features.cloud
      features.work
    ];

    # Configuration for this host alone
    homeModule = {
      programs.git.settings.user.email = "work@example.com";
    };
  };
}
```

## Usage

### Setup

```bash
./bootstrap.sh
```

It installs Determinate Nix, adds the `sudo` and `admin` groups to
`trusted-users`, and restarts the daemon.

### Running

We provide [`just`][just] targets. Run `./just --list` to see what is available.
For normal maintenance, run:

```bash
./just update
```

This refreshes the flake inputs, moving packages to their latest packaged
versions, deploys the current system and home configuration, and refreshes the
`direnv` caches (see [above][terms]). The home configuration builds and retains
the project shells.

To deploy to a remote host, run `./just update-host <hostname>`. The host needs
the `deploy-rs` feature, which gives it deploy-rs profiles. To deploy only the
system or home deploy-rs profile, run `./just update-host-system <hostname>` or
`./just update-host-home <hostname>`. Only Linux hosts have a separate home
profile. The system profile of a macOS host includes its home configuration.

The individual steps can also be run separately.

[just]: https://just.systems/
[terms]: #terms

#### `./just update-flake`

Update flake inputs and refresh derived package data without advancing unrelated
local source pins. Specify inputs to update only those, for example
`./just update-flake llm-agents`. Each input update and its required refreshes
form one transaction. Failed transactions are restored; independent updates
continue. The command reports failures and exits nonzero if any update failed.

An input pinned to a release tag in its URL, such as `codex-plugin-cc`, does not
move this way. `update-pkgs` moves those.

#### `./just update-pkgs`

Run every registered updater. A package updater refreshes that package's source
metadata and any dependency pins it needs. A tag-pinned flake input's updater
moves the release tag in `flake.nix` and relocks that input. Each updater runs
after the updaters of its package's dependencies, which `update-plan` reads from
the derivation graph. `./just update-pkg <name>` runs a single one, for example
`./just update-pkg chainctl` or `./just update-pkg hermes-agent`.

Use `./just update-pkg caddy --refresh` to regenerate Caddy's combined source
hashes without upgrading its plugins. `nix run .#update-all -- --refresh` runs
every registered refresh. Packages without a refresh operation reject that flag.
Both local and scheduled updates use the same rollback and reporting rules. See
[package maintenance] for source policies and directory ownership.

[package maintenance]: docs/architecture.md#packages-and-updates

#### `./just update-system`

Rebuild and activate the system configuration. macOS also updates the embedded
home configuration. NixOS and generic Linux use `update-home` separately.

#### `./just update-home`

_Linux only. On macOS the system configuration includes the home configuration,
so `update-system` updates both._

Update the standalone `home-manager` configuration only. It runs as the user
without `sudo` and leaves the running system untouched.

#### `./just refresh-direnvs`

Refresh nix-direnv caches for this host's configured project directories after
switching the home configuration. Home Manager builds and retains the shells;
cache refresh prepares their environments for the next directory entry.
`./just update` runs this step after a successful switch and then removes any
legacy separate shell roots. Standalone refresh preserves those roots.

### Development toolchains

The `development.mise` subfeature is included by default in `development`. It
uses [mise] to install Node's current LTS release and the latest stable versions
of Go, `golangci-lint` and Python. Mise checks for updates in the background at
shell prompts, at most once every 24 hours per tool, and retains its default
release-age policy. Run `mise upgrade --global` to check immediately. Nix
manages mise itself from the unstable package set.

Mise downloads precompiled Node and Python builds on every host. On NixOS its
default is to compile them from source, so the configuration sets
`all_compile = false`. The downloaded binaries run through `nix-ld`.

Entering a directory installs missing tools requested by `mise.toml`,
`.tool-versions`, or enabled Go, Node and Python version files such as `.nvmrc`
and `.python-version`. Trust new project configuration with `mise trust` when
prompted. Project requests override the global defaults and are not changed by
automatic updates.

Mise tools take precedence over ordinary Nix profile tools. Explicit direnv dev
shells can override mise. The shared Go shell appends Nix's `go` and
`golangci-lint` to `PATH` as fallbacks so mise can select both tools per
project. Nix still provides `gopls`, `gotools` and Delve.

[mise]: https://mise.jdx.dev/

### Checks

Run `./just fmt` to check and fix formatting errors, `./just check` to run
broader static analysis, and `./just lint` to run them both.

The development shell and `./just` use [iets] to cache local evaluation across
edits. Run `DOTFILES_IETS= ./just check` to compare with Nix. CI uses Nix, as
does the final `nix flake check` for schema validation and native builds.

[iets]: https://github.com/numtide/iets

Pre-commit evaluates every system and Home Manager profile. It compares native
check and package derivation paths with those for `HEAD` and builds new or
changed targets. The staged formatter runs treefmt and Statix. The
repository-wide formatting checks stay in `./just check`. The hook skips the
`local-packages` aggregate because it includes unchanged packages.

Run `./just check-staged --plan` to preview the builds when all tracked edits
are staged. The hook caches manifests by Git tree. The first run also evaluates
the parent revision if its manifest is missing.

For packages with a `passthru.ci.aggregatePackage`, pre-commit builds the same
variant as `local-packages`. For the [prompt conformance
suite][prompt-conformance], the catalogue runner depends on the Python checks
and omits the benchmark toolchains.

[prompt-conformance]: pkgs/claude-prompt-conformance/README.md

### Debugging and exploration

To find packages, run `./just search <query>` and `./just info <package>`.

Try `./just why <package>` and `./just deps <package>` to trace why something is
installed. If a build fails, inspect logs with `./just log <package>`, and open
a REPL with `./just repl` for deeper investigation.

If an update goes wrong, inspect history with `./just generations`, review
recent generations with `./just history 5`, and compare two known generations
with `./just diff <gen1> <gen2>`.

## NixOS

Some hosts in this repo run [NixOS][nixos] itself; the others use `nix-darwin`
or `system-manager`. A NixOS host's record in `hosts/` sets `os = "nixos"`.

Like everything else in this repo, these systems are declarative, but a full OS
install has to be provisioned before it can be updated. The steps below cover
that.

[nixos]: https://nixos.org/

### Generating keys

A new NixOS host needs cryptographic keys before it can decrypt secrets. Run:

```bash
./just generate-host-keys <host>
```

The recipe generates the host's SSH and age keys and a user SSH key, and asks
you for the user's login password. It writes the new keys and the host's secrets
to the secrets repo, commits and pushes that repo, and then adds the user SSH
key to your GitHub account. `scripts/generate-host-keys.bash` lists each step.

### Netboot / PXE

If the target machine has no OS on disk yet, netboot a minimal NixOS installer
using [`pixiecore`][pixiecore]:

```bash
./just netboot <host>
```

PXE-boot the target on the same network segment and find its IP. If the machine
already has a live environment reachable over SSH, skip this step.

[pixiecore]: https://github.com/danderson/netboot/tree/main/pixiecore

### Installing

Once the target is reachable over SSH, install with
[`nixos-anywhere`][nixos-anywhere]. Pass the keys directory printed by
`generate-host-keys` to inject them into the installed system:

```bash
./just install <host> <ip-or-hostname> /path/to/keys-dir
```

The keys are cleaned up locally after a successful install. The SSH host key is
installed at `/etc/ssh/ssh_host_ed25519_key` and the user age key at
`~/.config/sops/age/keys.txt`. Without a keys directory the install proceeds but
the host won't be able to decrypt secrets until keys are provided manually.

The install activates only the system configuration. Run
`./just update-host <host>`, or `./just update-home` on the host, to activate
the home configuration.

[nixos-anywhere]: https://github.com/nix-community/nixos-anywhere

### Updating

After the initial install, push configuration changes with:

```bash
./just update-host <host>
```

### Cleanup

Track disk usage growth with `./just size` and `./just sizes`, and delete
generations older than `<days>` with `./just gc <days>` (defaults to 30).

### New host

Create `hosts/HOSTNAME.nix` to add a new host:

```nix
{config, ...}: {
  dotfiles.hosts.HOSTNAME = {
    hostname = "hostname.example.com";
    os = "darwin";  # or "generic-linux" (system-manager) or "nixos"
    arch = "aarch64";  # or "x86_64"
    motd = "Welcome to HOSTNAME";
    features = [config.dotfiles.features.base];
  };
}
```

A host with hardware or disk configuration of its own is a directory instead,
`hosts/HOSTNAME/`, whose `default.nix` imports the files beside it from its
`systemModule`. `hosts/bonington/` is the example to copy.

## Secrets

Secrets are managed with [sops-nix], which decrypts them at activation time
using an [age] key derived from an SSH private key.

### Generating the age key

Key generation is handled by `./just generate-host-keys <host>` as part of the
[installation process](#generating-keys). Both the SSH host key (system-level
decryption) and a dedicated user age key are generated and injected during
install. The user key is written in standard age format at
`~/.config/sops/age/keys.txt`.

### Other hosts

On Darwin and Linux (system-manager) hosts, the simplest option is to generate a
standard age identity for `sops`:

```sh
mkdir -p ~/.config/sops/age
chmod 700 ~/.config/sops ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
```

Then derive the age public key and add it to `.sops.yaml` in the
[dotfiles-secrets] repo so that secrets can be encrypted for this host:

```sh
nix shell nixpkgs#age -c age-keygen -y ~/.config/sops/age/keys.txt
```

You can also use an SSH private key that you already have as the age identity.
Convert it into `keys.txt` in place of the `age-keygen -o` step above:

```sh
mkdir -p ~/.config/sops/age
chmod 700 ~/.config/sops ~/.config/sops/age
nix shell nixpkgs#ssh-to-age -c sh -c 'ssh-to-age -private-key -i ~/.ssh/your_key >> ~/.config/sops/age/keys.txt'
chmod 600 ~/.config/sops/age/keys.txt
```

The private key material must never be committed or added to the Nix store.

### Evaluating without the secrets repository

Modules read the `secrets` input only through the `secrets` argument from
`lib/secrets.nix`. To evaluate or build without access to the [dotfiles-secrets]
repository, pass the stub in `flake/secrets-stub` in its place:

```sh
nix build --override-input secrets ./flake/secrets-stub .#…
```

Against the stub, every secrets file and key counts as present, sops-nix skips
its evaluation-time check of each file, and the Falcon module installs a fake
sensor. Each host then has the configuration that it would have with all of its
secrets. Its sops manifests refer to files that do not exist, so it cannot be
activated.

[age]: https://github.com/FiloSottile/age
[dotfiles-secrets]: https://github.com/iainlane/dotfiles-secrets
[sops-nix]: https://github.com/Mic92/sops-nix
