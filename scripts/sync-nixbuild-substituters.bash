#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash coreutils jq openssh
#!nix-shell -I nixpkgs=flake:nixpkgs
# shellcheck shell=bash

# Sync nixbuild.net account substituters and trusted keys from the settings
# that this flake gives CI for the remote builder.
#
# Usage: sync-nixbuild-substituters

set -euo pipefail

# shellcheck source=scripts/lib/just-common.bash
source "$(dirname "${BASH_SOURCE[0]}")/lib/just-common.bash"

ensure_repo_root

tmp="$(make_temp_file)"

publish_inputs="$(nix eval --json .#nix.publishInputs)"

mapfile -t substituters < <(
	printf '%s' "${publish_inputs}" |
		jq -r '.remoteSubstituters | split(",")[] | select(. != "")'
)
mapfile -t trusted_public_keys < <(
	printf '%s' "${publish_inputs}" |
		jq -r '.remoteTrustedKeys | split(",")[] | select(. != "")'
)

# The command file starts by resetting both lists, so sending it with either
# list empty would drop the account back to nixbuild.net's own defaults.
if ((${#substituters[@]} == 0)) || ((${#trusted_public_keys[@]} == 0)); then
	die ".#nix.publishInputs yielded ${#substituters[@]} substituters and ${#trusted_public_keys[@]} trusted public keys; leaving the account settings alone"
fi

{
	echo "settings substituters --reset"
	for substituter in "${substituters[@]}"; do
		printf 'settings substituters --add %q\n' "${substituter}"
	done

	echo "settings trusted-public-keys --reset"
	for trusted_public_key in "${trusted_public_keys[@]}"; do
		printf 'settings trusted-public-keys --add %q\n' "${trusted_public_key}"
	done

	echo "settings substituters --show"
	echo "settings trusted-public-keys --show"
	echo "exit"
} >"${tmp}"

log_step "Syncing nixbuild.net account cache settings"
ssh -T nixbuild-admin <"${tmp}"
