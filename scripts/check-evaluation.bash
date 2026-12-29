#!/usr/bin/env bash

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
evaluation_config="$(<"${script_dir}/../lib/nix/evaluation.conf")"
export NIX_CONFIG="${NIX_CONFIG:-}"$'\n'"${evaluation_config}"

evaluator=nix
if [[ -z "${CI:-}" && -n "${DOTFILES_IETS:-}" ]]; then
	evaluator="${DOTFILES_IETS}"
	export IETS_NIX_FALLBACK=never
fi

if [[ "$#" -eq 2 && "$1" == --raw && "$2" == .#.* ]]; then
	exec "${evaluator}" eval "$@" --option allow-import-from-derivation false
fi

case "$*" in
'' | --manifest | --all-checks) ;;
*) exec nix eval "$@" --option allow-import-from-derivation false ;;
esac

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT

evaluate() {
	"${evaluator}" eval --raw ".#.evaluation.$1" --option allow-import-from-derivation false
}

evaluate inventory >"${scratch}/inventory"
if [[ ! -s "${scratch}/inventory" ]]; then
	printf 'The evaluation inventory is empty.\n' >&2
	exit 1
fi

cut -f 2 "${scratch}/inventory" | LC_ALL=C sort | uniq -d >"${scratch}/duplicates"
if [[ -s "${scratch}/duplicates" ]]; then
	printf 'The evaluation inventory contains duplicate targets:\n' >&2
	cat "${scratch}/duplicates" >&2
	exit 1
fi

cut -f 1 "${scratch}/inventory" | uniq >"${scratch}/shards"
while IFS= read -r shard; do
	if [[ ! "${shard}" =~ ^[a-zA-Z0-9._-]+$ ]]; then
		printf 'Invalid evaluation shard: %s\n' "${shard}" >&2
		exit 1
	fi

	evaluate "shards.${shard}" || {
		status=$?
		printf 'Evaluation shard failed: %s\n' "${shard}" >&2
		exit "${status}"
	}
done <"${scratch}/shards" >"${scratch}/manifest"

cut -f 1,2 "${scratch}/manifest" >"${scratch}/evaluated"
if [[ "$(<"${scratch}/evaluated")" != "$(<"${scratch}/inventory")" ]]; then
	printf 'The evaluated targets differ from the evaluation inventory.\n' >&2
	exit 1
fi

case "${1:-}" in
--manifest) cut -f 2,3 "${scratch}/manifest" ;;
--all-checks) evaluate remainingChecks ;;
*) printf 'Evaluation passed.\n' ;;
esac
