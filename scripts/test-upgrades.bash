#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
	echo "usage: $0 BASE [CANDIDATE]" >&2
	exit 2
fi

cd "$(git rev-parse --show-toplevel)"
base=$(git rev-parse --verify --end-of-options "$1^{commit}")
candidate=$(git rev-parse --verify --end-of-options "${2:-HEAD}^{commit}")
repo=$(python3 -c 'import pathlib; print(pathlib.Path.cwd().as_uri())')

exec nix build --no-link --print-out-paths --option allow-import-from-derivation false \
	--no-write-lock-file \
	--override-input base "git+$repo?rev=$base&allRefs=1" \
	--override-input candidate "git+$repo?rev=$candidate&allRefs=1" \
	--override-input base/secrets ./flake/secrets-stub \
	--override-input candidate/secrets ./flake/secrets-stub \
	./scripts/upgrades#tests
