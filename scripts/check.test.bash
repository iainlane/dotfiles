#!/usr/bin/env bash

set -euo pipefail

source_root="${1}"
test_dir="$(mktemp -d)"
trap 'rm -rf "${test_dir}"' EXIT

mkdir -p "${test_dir}/bin" "${test_dir}/scripts" "${test_dir}/lib/nix"
cp "${source_root}/justfile" "${test_dir}/justfile"
cp "${source_root}/scripts/check-evaluation.bash" "${test_dir}/scripts/"
cp "${source_root}/lib/nix/evaluation.conf" "${test_dir}/lib/nix/"

# The Linux build sandbox has no /usr/bin/env.
sed -i "1s|^#!.*|#!${BASH}|" "${test_dir}/scripts/check-evaluation.bash"

printf '#!%s\n' "${BASH}" >"${test_dir}/bin/gh"
printf 'exit 1\n' >>"${test_dir}/bin/gh"

printf '#!%s\n' "${BASH}" >"${test_dir}/bin/nix"
cat >>"${test_dir}/bin/nix" <<'EOF'
set -euo pipefail

[[ "${NIX_CONFIG}" == *'allow-import-from-derivation = false'* ]]

if [[ "${1}" == eval ]]; then
	[[ "${*: -3}" == '--option allow-import-from-derivation false' ]]
	printf '%s ' "${0##*/}" >>"${CHECK_TEST_LOG}"
	case "${3}" in
	.#.evaluation.inventory)
		printf 'inventory\n' >>"${CHECK_TEST_LOG}"
		printf 'system-aarch64-linux\taarch64-linux/checks-first\n'
		if [[ "${CHECK_TEST_MODE:-}" == duplicate ]]; then
			printf 'system-aarch64-linux\taarch64-linux/checks-first\n'
		fi
		printf 'system-aarch64-linux\taarch64-linux/checks-second\n'
		printf 'x86_64-linux-packages\tx86_64-linux/packages\n'
		;;
	.#.evaluation.shards.system-aarch64-linux)
		printf 'shard system-aarch64-linux\n' >>"${CHECK_TEST_LOG}"
		[[ "${CHECK_TEST_MODE:-}" != failed-shard ]] || exit 17
		printf 'system-aarch64-linux\taarch64-linux/checks-first\t/nix/store/first.drv\n'
		if [[ "${CHECK_TEST_MODE:-}" != missing-target ]]; then
			printf 'system-aarch64-linux\taarch64-linux/checks-second\t/nix/store/second.drv\n'
		fi
		;;
	.#.evaluation.shards.x86_64-linux-packages)
		printf 'shard x86_64-linux-packages\n' >>"${CHECK_TEST_LOG}"
		printf 'x86_64-linux-packages\tx86_64-linux/packages\t/nix/store/packages.drv\n'
		;;
	.#.evaluation.remainingChecks) printf 'remaining checks\n' >>"${CHECK_TEST_LOG}" ;;
	*) exit 2 ;;
	esac
	exit 0
fi

[[ "${0##*/}" == nix ]]
printf '%s\n' "$*" >>"${CHECK_TEST_LOG}"
EOF
chmod +x "${test_dir}/bin/gh" "${test_dir}/bin/nix"

ln -s nix "${test_dir}/bin/iets"
export PATH="${test_dir}/bin:${PATH}"
export CHECK_TEST_LOG="${test_dir}/commands"
export DOTFILES_IETS="${test_dir}/bin/iets"
unset CI

check_commands() {
	local evaluator="$1"
	: >"${CHECK_TEST_LOG}"
	just --justfile "${test_dir}/justfile" --working-directory "${test_dir}" \
		check --keep-going

	local actual expected
	actual="$(<"${CHECK_TEST_LOG}")"
	expected="${evaluator} inventory
${evaluator} shard system-aarch64-linux
${evaluator} shard x86_64-linux-packages
${evaluator} remaining checks
flake check --keep-going --option allow-import-from-derivation false"

	if [[ "${actual}" != "${expected}" ]]; then
		printf 'Expected check commands:\n%s\nActual check commands:\n%s\n' "${expected}" "${actual}" >&2
		exit 1
	fi
}

check_commands iets
CI=true check_commands nix
DOTFILES_IETS='' check_commands nix

printf 'All systems are evaluated; only native checks are built.\n'

manifest="$(bash "${test_dir}/scripts/check-evaluation.bash" --manifest)"
expected="$(printf '%s\t%s\n' \
	aarch64-linux/checks-first /nix/store/first.drv \
	aarch64-linux/checks-second /nix/store/second.drv \
	x86_64-linux/packages /nix/store/packages.drv)"
[[ "${manifest}" == "${expected}" ]]

for failure in duplicate failed-shard missing-target; do
	if CHECK_TEST_MODE="${failure}" bash "${test_dir}/scripts/check-evaluation.bash" >"${test_dir}/output"; then
		printf 'The gate accepted fixture failure: %s\n' "${failure}" >&2
		exit 1
	fi
	[[ ! -s "${test_dir}/output" ]]
done

printf 'A complete manifest passes; duplicate targets, failed shards and incomplete shards are rejected.\n'

printf '#!%s\nexit 1\n' "${BASH}" >"${test_dir}/bin/git"
chmod +x "${test_dir}/bin/git"

actual="$(DOTFILES_IETS="echo" bash "${source_root}/scripts/check-prompt-conformance.bash" .#fixture)"
expected='--iets-option fix-hashes never build --builder daemon .#fixture --option allow-import-from-derivation false'
if [[ "${actual}" != "${expected}" ]]; then
	printf 'Expected prompt build: %s\nActual prompt build: %s\n' "${expected}" "${actual}" >&2
	exit 1
fi
