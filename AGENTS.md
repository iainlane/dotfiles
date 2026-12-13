# Repository instructions

## Nix validation

Use Git flake references for local validation: `.` or `.#...`. Do not use
`path:.`, because it includes ignored working-tree files in the flake source and
can change how checks run.

Before validating a change with new files, run
`git add --intent-to-add -- path/to/file` for each new file in the change. Git
flake sources then include the file without staging its contents. Use explicit
paths and leave unrelated untracked files alone.

Run Nix commands through `direnv exec .` when the allowed `.envrc` is not
already active.

`./scripts/check-evaluation.bash` evaluates every host profile and planned CI
target with import-from-derivation disabled. Evaluation must not build packages,
even when their outputs are cached. Local validation, pre-commit and the
Cupboard workflows use the policy in `lib/nix/evaluation.conf`. The gate
enforces the policy after command-line options. Update workflows use the
cache-only settings in `nix.substituterConfig`.

`./just check` runs that evaluation gate, evaluates all configured systems and
builds checks for the native system. CI builds checks for every system through
the Cupboard target lists. Validation of fork pull requests and merge groups
uses native runners for each system; publication uses the configured per-system
cohorts and remote builders.

Modules read the private `secrets` input only through the `secrets` argument
from `lib/secrets.nix`. A CI job without the deploy key locks the input to the
stub in `flake/secrets-stub` and builds every target against it. To do the same
locally, pass `--override-input secrets ./flake/secrets-stub`.

Checks remain available locally on every supported system. A check declares its
CI policy in `passthru.ci`, and `lib/ci.nix` applies the defaults:

- `runOnce = true` runs one instance, on the validation system.
- `cohort = "deployment"` with `host = "<name>"` publishes the check with that
  host's outputs.

Wrap a check that reads a host's configuration in `lib.lazyDerivation`, so that
planning can read its policy without evaluating the host.

Host outputs are published in one cohort for each system and operating system.
The deployment schema runs once, and each deploy-rs node's activation check is
published with that node's outputs.

CI builds Linux checks on nixbuild.net, and `lib/nixbuild.nix` lists the system
features that it supports on each system. Cupboard leaves out a check that
requires a feature missing on its system, such as a NixOS test on aarch64-linux.
Do not restrict a check's platforms to keep it off nixbuild.net.
