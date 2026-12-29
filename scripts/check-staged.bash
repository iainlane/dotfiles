#!/usr/bin/env bash
set -euo pipefail

system="${1:-}"
if [[ "$#" -gt 2 || ("$#" -eq 2 && "$2" != --plan) || ! "${system}" =~ ^[a-zA-Z0-9_-]+$ ]]; then
	printf 'Usage: %s SYSTEM [--plan]\n' "$0" >&2
	exit 2
fi

if ! git diff --quiet --; then
	printf 'The working tree differs from the index. Run this check through the pre-commit hook or stage the remaining edits.\n' >&2
	exit 1
fi

evaluation_config="$(<lib/nix/evaluation.conf)"
export NIX_CONFIG="${NIX_CONFIG:-}"$'\n'"${evaluation_config}"
export IETS_NIX_FALLBACK=never
evaluator="${DOTFILES_IETS:-nix}"
if [[ -n "${CI:-}" ]]; then
	evaluator=nix
fi

evaluate() {
	"${evaluator}" eval --raw "$@" --option allow-import-from-derivation false
}

tree="$(git write-tree)"
schema="$(git hash-object scripts/commit-targets.nix)"
cache="$(git rev-parse --git-path "check-staged/${system}/${evaluator##*/}/${schema}")"
mkdir -p "${cache}"
scratch="$(mktemp -d "${cache}/run.XXXXXXXX")"
trap 'rm -rf "${scratch}"' EXIT

validate() {
	jq -es '
		length == 1 and (.[0] |
			type == "object" and length > 0 and
			all(keys[]; startswith("checks.") or startswith("packages.")) and
			all(.[]; type == "string" and test("^/nix/store/[^/]+[.]drv$")))
	' "$1" >/dev/null || {
		printf 'Invalid commit manifest in %s.\n' "$1" >&2
		return 1
	}
}

if head="$(git rev-parse --verify --quiet HEAD)"; then
	parent="$(git rev-parse "${head}^{tree}")"
	baseline="${cache}/${parent}"
	if [[ ! -f "${baseline}" ]] || ! validate "${baseline}"; then
		path="$(pwd -P | jq -Rr 'split("/") | map(@uri) | join("/")')"
		ref="git+file://${path}?rev=${head}"
		if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then
			ref+='&shallow=1'
		fi
		expr="($(<scripts/commit-targets.nix)) \"${system}\" (builtins.getFlake \"${ref}\")"
		evaluate --expr "${expr}" >"${scratch}/base"
		validate "${scratch}/base"
		mv "${scratch}/base" "${baseline}"
	fi
else
	baseline="${scratch}/base"
	echo '{}' >"${baseline}"
fi

evaluate ".#.evaluation.local.${system}" >"${scratch}/staged"
validate "${scratch}/staged"
jq -r --slurpfile old "${baseline}" '
	. as $new | keys[] as $target |
	select($new[$target] != $old[0][$target]) |
	".#.\($target)"
' "${scratch}/staged" >"${scratch}/targets"

mapfile -t targets <"${scratch}/targets"

if ! git diff --quiet -- || [[ "$(git write-tree)" != "${tree}" ]]; then
	printf 'The staged or working tree changed during evaluation. Retry the commit.\n' >&2
	exit 1
fi

printf 'Selected %d native build targets.\n' "${#targets[@]}"
cat "${scratch}/targets"
if [[ "${2:-}" == --plan ]]; then
	exit 0
fi
if [[ "${#targets[@]}" -gt 0 ]]; then
	nix build --no-link "${targets[@]}" --option allow-import-from-derivation false
fi
mv "${scratch}/staged" "${cache}/${tree}"
