#!/usr/bin/env just --justfile
# Nix dotfiles management commands

# `gh auth token` prints nothing when nobody is logged in, and `just` still
# exports GITHUB_TOKEN with that empty value. The shell prefix below unsets
# it before each linewise recipe runs.
set shell := ["bash", "-c", "ulimit -n 4096; set -euo pipefail; [ -n \"${GITHUB_TOKEN:-}\" ] || unset GITHUB_TOKEN; eval \"$1\"", "-"]

set lazy

# GitHub token for private repo access (appended to NIX_CONFIG for all recipes)

gh-token := `gh auth token 2>/dev/null || true`
export GITHUB_TOKEN := gh-token
token-config := if gh-token != '' { "access-tokens = github.com=" + gh-token + "\nimpure-env = GITHUB_TOKEN=" + gh-token } else { "" }
nix-config-base := env('NIX_CONFIG', '')
nix-config-sep := if nix-config-base != '' { if token-config != '' { "\n" } else { "" } } else { "" }
export NIX_CONFIG := nix-config-base + nix-config-sep + token-config
# Secrets repository URL (cloned for key management)

secrets_repo := "git+ssh://git@github.com/iainlane/dotfiles-secrets"

# Primary user account, taken from `flake.username` so the home deploy profile
# and the installer agree with the configuration

username := `./scripts/check-evaluation.bash --raw .#.username`

# Path to the system profile

system-profile := "/nix/var/nix/profiles/system"

# Default recipe: list available commands
default:
    @just --list

# Update flake inputs (all, or specific ones if provided). Inputs pinned to a
# release tag, such as catppuccin-palette, can't be moved this way; use update-pkg.
[positional-arguments]
update-flake *inputs:
    #!/usr/bin/env bash
    set -euo pipefail
    [ -n "${GITHUB_TOKEN:-}" ] || unset GITHUB_TOKEN
    exec nix run .#update-flake -- "$@"

# Update a local package or selected flake input to its latest upstream version
# (e.g. just update-pkg chainctl, just update-pkg hermes-agent)
[positional-arguments]
update-pkg name *args:
    #!/usr/bin/env bash
    set -euo pipefail
    [ -n "${GITHUB_TOKEN:-}" ] || unset GITHUB_TOKEN
    name="$1"
    shift
    exec nix run ".#update-${name}" -- "$@"

# Run every package and tag-pinned-input updater in dependency order
update-pkgs:
    nix run .#update-all

# Rebuild and switch to the new system configuration
[macos]
update-system *args:
    nh darwin switch . {{ args }}

[linux]
update-system *args:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -f /etc/NIXOS ]]; then
        nh os switch {{ args }} .
    else
        # nh has no system-manager support yet, so run system-manager itself.
        sudo --preserve-env=NIX_CONFIG /nix/var/nix/profiles/default/bin/nix run .#system-manager -- switch --flake . {{ args }}
    fi

# Rebuild and switch to the new home-manager configuration. Linux only: on
# macOS the system configuration includes the home configuration, so
# update-system switches both.
[linux]
update-home *args:
    nh home switch . {{ args }}

[linux]
update: update-flake update-pkgs update-system update-home refresh-direnvs-after-switch

[macos]
update: update-flake update-pkgs update-system refresh-direnvs-after-switch

# Deploy to a remote host via deploy-rs (all profiles by default)
update-host hostname *args:
    just deploy-host {{ hostname }} {{ hostname }} {{ args }}

# Deploy the system profile to a remote host via deploy-rs
update-host-system hostname *args:
    just deploy-host {{ hostname }} {{ hostname }}.system {{ args }}

# Deploy the home profile to a remote host via deploy-rs. Only Linux hosts have
# one; the system profile of a macOS host includes the home configuration.
update-host-home hostname *args:
    just deploy-host {{ hostname }} {{ hostname }}.{{ username }} {{ args }}

[private]
deploy-host hostname target *args:
    nix run .#deploy-rs -- --skip-checks --interactive-sudo true --hostname '{{ hostname }}.home.orangesquash.org.uk' .#{{ target }} {{ args }}

# Refresh the direnv caches for this host's project directories
refresh-direnvs:
    ./scripts/refresh-direnvs.bash

[private]
refresh-direnvs-after-switch:
    ./scripts/refresh-direnvs.bash --after-switch

# Search for a package in nixpkgs
search query *args:
    nh search {{ query }} {{ args }}

# Show detailed info about a package
info package:
    nix eval nixpkgs#{{ package }}.meta --json | nix run nixpkgs#jq -- -r '.'

# Show the build log for a package
log package *args:
    nix log {{ args }} nixpkgs#{{ package }}

# Show why a package is in the system closure
why package *args:
    nix why-depends {{ args }} {{ system-profile }} nixpkgs#{{ package }}

# Show the dependency tree for a package
deps package *args:
    nix path-info -rsSh {{ args }} nixpkgs#{{ package }}

# List system generations
generations:
    nix profile history --profile {{ system-profile }}

# Show flake inputs and their revisions
inputs *args:
    nix flake metadata {{ args }}

# Delete old generations and garbage collect
gc days="30":
    ./scripts/gc.bash "{{ days }}"

# Open a nix repl with the flake loaded
repl *args:
    nix repl {{ args }} .

# Format nix files
fmt *args:
    nix fmt {{ args }}

# Evaluate all systems and build checks for the native system
check *args:
    ./scripts/check-evaluation.bash --all-checks
    NIX_CONFIG="${NIX_CONFIG:-}"$'\n'"$(<lib/nix/evaluation.conf)" nix flake check {{ args }} --option allow-import-from-derivation false

# Evaluate host profiles and build changed native outputs. Pass --plan to list them.
[positional-arguments]
check-staged *args:
    #!/usr/bin/env bash
    set -euo pipefail
    ulimit -n 4096
    [ -n "${GITHUB_TOKEN:-}" ] || unset GITHUB_TOKEN
    system="$(nix eval --raw --impure --expr builtins.currentSystem)"
    exec ./scripts/check-staged.bash "$system" "$@"

# Lint: format and check the flake
lint: fmt check

# Show closure size of current system
size:
    nix path-info -sSh {{ system-profile }}

# Show closure size of all system generations
sizes:
    @for gen in /nix/var/nix/profiles/system-*-link; do \
        printf "%s\t" "$(basename "${gen}")"; \
        nix path-info -sSh "${gen}" | awk -F'\t' '{print $3}'; \
    done | sort -t- -k2 -n

# Show what changed between two generations (e.g. just diff 161 162)
diff gen1 gen2:
    nvd diff /nix/var/nix/profiles/system-{{ gen1 }}-link /nix/var/nix/profiles/system-{{ gen2 }}-link

# Show history of last n system generations
history n="1" *args:
    #!/usr/bin/env bash
    set -euo pipefail

    current=$(basename "$(readlink {{ system-profile }})" | grep -oE '[0-9]+')
    min=$((current - {{ n }}))
    nvd history -p {{ system-profile }} -m "${min}" {{ args }}

# Install NixOS on a remote target via nixos-anywhere
install host target keys_dir="" phases="":
    ./scripts/install.bash "{{ host }}" "{{ target }}" "{{ username }}" "{{ keys_dir }}" "{{ phases }}"

# Serve a PXE/netboot installer for a host using keys from ssh-agent
netboot host *args:
    ./scripts/netboot.bash "{{ host }}" {{ args }}

# Build an ISO installer image for a host
build-iso host:
    ./scripts/build-iso.bash "{{ host }}"

# Sync nixbuild.net's substituters and trusted public keys with this repo's shared cache configuration.
sync-nixbuild-substituters:
    ./scripts/sync-nixbuild-substituters.bash

# Install NixOS onto a locally-connected drive
install-local host device:
    @echo "Installing NixOS on {{ host }} to {{ device }}"
    sudo nix run .#disko -- \
      --mode destroy,format,mount hosts/{{ host }}/disks.nix \
      --arg device '"{{ device }}"'
    sudo nixos-install --flake .#{{ host }} --root /mnt

# Build and run a NixOS VM for testing
vm host:
    nixos-rebuild build-vm --flake .#{{ host }}
    result/bin/run-*-vm

# Generate SSH host key and age keys into a directory
[private]
generate-keys host keys_dir:
    ./scripts/generate-keys.bash "{{ host }}" "{{ keys_dir }}"

# Prompt for a user passphrase, hash it, and encrypt with sops
[private]
generate-user-secrets host keys_dir secrets_dir:
    ./scripts/generate-user-secrets.bash "{{ host }}" "{{ keys_dir }}" "{{ secrets_dir }}"

# Generate secure boot PCR signing keys and encrypt with sops
[private]
generate-secureboot-secrets host secrets_dir:
    ./scripts/generate-secureboot-secrets.bash "{{ host }}" "{{ secrets_dir }}"

# Generate borgmatic encryption passphrase and encrypt with sops
[private]
generate-borgmatic-secrets host secrets_dir:
    ./scripts/generate-borgmatic-secrets.bash "{{ host }}" "{{ secrets_dir }}"

# Generate all keys and secrets for a new NixOS host, or re-key one with --rekey
generate-host-keys host *args:
    ./scripts/generate-host-keys.bash "{{ host }}" "{{ secrets_repo }}" {{ args }}

# Generate the AgentsView secrets for every host that needs them, or those named
generate-agentsview-secrets *hosts:
    ./scripts/with-secrets-repo.bash "{{ secrets_repo }}" \
        "agentsview: add the missing secrets" \
        nix run .#generate-agentsview-secrets -- --repo-root "{{ justfile_directory() }}" {{ hosts }}

# Generate the restic R2 secrets for every host that backs up, or those named.
# Pass --rotate to replace a host's bucket token and repository password.
generate-restic-secrets *hosts:
    ./scripts/with-secrets-repo.bash "{{ secrets_repo }}" \
        "restic: add the missing R2 credentials" \
        ./scripts/generate-restic-secrets.bash {{ hosts }}
