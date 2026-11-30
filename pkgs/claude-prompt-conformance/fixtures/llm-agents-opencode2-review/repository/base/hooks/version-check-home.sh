# shellcheck shell=bash

versionCheckHome() {
	export HOME
	HOME=$(mktemp -d)
}

preVersionCheckHooks+=(versionCheckHome)
