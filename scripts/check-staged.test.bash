#!/usr/bin/env bash
set -euo pipefail

root="$1"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT

manifest="$(nix eval --store dummy:// --raw --file "${root}/scripts/commit-targets.nix" \
	--option experimental-features nix-command --option allow-import-from-derivation false \
	--apply 'targets: targets "native" {
		checks.native = {
			test.drvPath = "test.drv";
			treefmt = throw "full-tree formatting";
			statix = throw "full-tree lint";
		};
		checks.other = throw "non-native check";
		legacyPackages.native.localPackages = {
			app = {};
			suite = {};
			unavailable = throw "unsupported platform";
		};
		packages.native = {
			app.drvPath = "app.drv";
			installer = throw "installer image";
			suite = {
				drvPath = throw "benchmark fixtures";
				passthru.ci.aggregatePackage.drvPath = "catalogue.drv";
			};
			local-packages = throw "aggregate";
		};
	}')"
[[ "${manifest}" == '{"checks.native.\"test\"":"test.drv","packages.native.\"app\"":"app.drv","packages.native.\"suite\".passthru.ci.aggregatePackage":"catalogue.drv"}' ]]

cd "${scratch}"
export HOME="${scratch}" PATH="${scratch}/bin:${PATH}"
unset CI GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE
git init -q
mkdir -p scripts lib/nix bin
cp "${root}"/scripts/{check-staged.bash,commit-targets.nix} scripts/
cp "${root}"/lib/nix/evaluation.conf lib/nix/
printf '#!%s\n' "${BASH}" >bin/nix
cat >>bin/nix <<'EOF'
set -euo pipefail
[[ "${NIX_CONFIG}" == *'allow-import-from-derivation = false'* ]]
case "$1" in
eval)
	[[ "${*: -3}" == '--option allow-import-from-derivation false' ]]
	case "$*" in
	*--expr*)
		echo baseline >>log
		echo '{"checks.test-system.\"changed\"":"/nix/store/old.drv","checks.test-system.\"deleted\"":"/nix/store/deleted.drv","checks.test-system.\"stable\"":"/nix/store/same.drv"}'
		;;
	*'.#.evaluation.local.test-system'*)
		[[ "${FAIL:-}" != eval ]] || exit 17
		echo staged >>log
		cat targets
		;;
	*) exit 2 ;;
	esac
	;;
build)
	echo "$*" >>log
	[[ "${FAIL:-}" != build ]] || exit 18
	;;
*) exit 2 ;;
esac
EOF
chmod +x bin/nix
ln -s nix bin/iets
export DOTFILES_IETS="${scratch}/bin/iets"

commit() {
	git -c user.name=Test -c user.email=test@example.org -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm fixture
}

touch fixture
git add -- scripts lib fixture
commit
echo '{"checks.test-system.\"added\"":"/nix/store/added.drv","checks.test-system.\"changed\"":"/nix/store/new.drv","checks.test-system.\"stable\"":"/nix/store/same.drv","packages.test-system.\"pkg\"":"/nix/store/pkg.drv"}' >targets
git add -- targets

run() {
	bash scripts/check-staged.bash test-system "$@"
}

expect() {
	diff -u - log <<<"$1"
	: >log
}

run --plan
expect $'baseline\nstaged'
expected=$'staged\nbuild --no-link .#.checks.test-system."added" .#.checks.test-system."changed" .#.packages.test-system."pkg" --option allow-import-from-derivation false'
if FAIL=build run; then
	exit 1
fi
expect "${expected}"
run
expect "${expected}"
commit
git rm -q -- fixture
run
expect staged
if FAIL='eval' run; then
	exit 1
fi
echo '{}' >targets
git add -- targets
if run; then
	exit 1
fi
echo unstaged >>targets
if run; then
	exit 1
fi
