# Architecture

The flake composes named components, host declarations and package definitions.
The internal configuration is under `dotfiles`; public flake outputs expose
builds, commands and the metadata required by external consumers.

## Component ownership

Host-selectable concerns live under `features/`. Framework modules live under
`flake/`. Each immediate child directory has a `default.nix` entry point. The
flake automatically imports these entry points. Each component explicitly
imports its helpers and child entry points.

A host feature owns its configuration, outputs and tests. Framework modules own
composition, host assembly, Nix policy, package discovery, updates, CI,
formatting, Git hooks, deployment and installers. They export native flake-parts
outputs and checks without registering as host features.

Composition code belongs to `flake/composition`. Domain-specific checks stay
with their feature or package. Shared backup-library checks belong to the backup
integration module.

## Features

Register a host feature under `dotfiles.features.<name>`:

```nix
{config, ...}: {
  dotfiles.features.example = {
    homeManager = ./home-manager.nix;
    checks = ./checks.nix;
  };

  dotfiles.flakeSystem.includes = [config.dotfiles.features.example];
}
```

A feature can contribute modules to these classes:

| Class                                                       | Evaluation context                                   |
| ----------------------------------------------------------- | ---------------------------------------------------- |
| `nixos`                                                     | NixOS configuration                                  |
| `darwin`                                                    | nix-darwin configuration                             |
| `systemManager`                                             | system-manager configuration                         |
| `homeManager`                                               | Home Manager configuration                           |
| `system`                                                    | The host's primary OS configuration class            |
| `inventory`                                                 | Typed host declarations before runtime configuration |
| `packages`, `apps`, `checks`, `devShells`, `legacyPackages` | Flake output modules                                 |

Class contributions accept a module or a list of modules. Definitions from
several files merge with source provenance. The `system` alias targets `nixos`,
`darwin` or `systemManager` according to the host's OS.

### Children and includes

Direct attributes define independently selectable child features:

```nix
{config, ...}: {
  dotfiles.features.example = {
    includes = [config.dotfiles.features.example.shell];
    shell.homeManager = ./shell.nix;
    editor.homeManager = ./editor.nix;
  };
}
```

Selecting `example` applies `example.shell`. Selecting `example.editor` applies
that child alone. Registering a child does not select it or its parent.

Class keys and the control fields `name` and `includes` have their declared
meanings. Other keys define child features. `provides` has no special meaning;
it is available as an ordinary child key.

Top-level registrations belong in their owner's `default.nix`. Child
contributions belong within that owner's directory. Paired roots such as
`agentsview` and `agentsview-server` may share an owner. The registration check
uses module definition provenance to enforce these rules without evaluating
module bodies.

### Conditional composition

`featureResolver.when` accepts a feature, a list of features or a context
predicate:

```nix
{config, featureResolver, ...}: {
  dotfiles.features.example.includes = [
    (featureResolver.when featureResolver.isLinux [{homeManager = ./linux.nix;}])
    (featureResolver.when config.dotfiles.features.ai [
      config.dotfiles.features.example.agent-tools
    ])
  ];
}
```

Predicates may inspect platform, OS, channel and selected-feature membership.
Resolution follows includes in order, applies exclusions and deduplicates named
features. Includes precede their parent. Cycles and unstable conditional
selections fail evaluation.

A module takes its platform from its package set, such as
`pkgs.stdenv.hostPlatform`. When a module has to differ by OS or channel, the
feature contributes a separate module through a predicate. The host record is
for machine facts such as the hostname.

Inline fragments contribute class modules without adding public feature
membership. Their identities follow their owner and include position.

## Hosts

A file under `hosts/` declares a typed host record:

```nix
{config, ...}: {
  dotfiles.hosts.example = {
    os = "generic-linux";
    arch = "x86_64";
    features = [config.dotfiles.features.base];
    homeModule.programs.git.settings.user.email = "user@example.com";
  };
}
```

A host with hardware or disk modules can use `<name>/default.nix`. Its record
specifies OS, architecture, channel, feature selection, exclusions and local
configuration modules. Derived fields include the system string and resolved
feature names. The host schema and assembly belong to `host-assembly`.

`excludes` removes a reached feature and its own includes. Excluding a directly
listed feature or a feature outside the selection is an error. Other includes
may still select dependencies of an excluded feature.

OS adapters instantiate NixOS, nix-darwin or system-manager. Shared helpers
build Home Manager modules and special arguments for both standalone and
embedded configurations. Stable hosts retain stable primary package sets and
receive the explicit unstable package set for integrations that require it.

Each host has one Home Manager configuration, and its adapter decides the form.
The NixOS and system-manager adapters build a standalone configuration, which
appears in `homeConfigurations` and gets its own deployment profile, so the home
configuration can be switched without switching the system. The nix-darwin
adapter embeds it in the system configuration. `homeResults` exposes the
`config` of every host's Home Manager configuration, whichever form it has.

## Systems

`dotfiles.systems` declares systems that hosts consume, such as a virtual
machine image that a host runs. Each entry is composed from its own feature
selection and resolved with `featureResolver.contextFor`, so a predicate that
requests `hostConfig` does not apply to it.

```nix
{
  config,
  lib,
  ...
}: {
  dotfiles.systems.example-guest = {
    os = "nixos";
    usedBy = config.dotfiles.features.example;
    parameters.hostname = lib.mkOption {type = lib.types.str;};
    parametersFor = host: {
      system = "${host.arch}-linux";
      inherit (host) channel;
      hostname = "${host.name}-guest";
    };
    features = [config.dotfiles.features.example.guest];
  };
}
```

`usedBy` takes a feature or a predicate. The hosts that satisfy it are the
system's consumers. `parametersFor` gives each consumer's parameters, which
always include `system` and `channel` and are checked against `parameters`.
`system-assembly` builds one instance for each distinct set of parameters.
Consumers with equal parameters share it. A host's Home Manager modules receive
its instances as the `systems` argument, and checks build an instance for any
parameters with `buildSystem`.

## Shared evaluation contexts

Expensive system-wide values belong in `perSystem.dotfiles.shared`. Flake-parts
shares each system's evaluation, and `flake/system-context/arguments.nix`
exposes that option as `flakeContext` for the current system and
`flakeContexts.${system}` for another system. These arguments are available in
native `perSystem` modules and other flake-level code, such as the OS adapters.
Runtime modules and feature output classes do not receive them: they receive
`pkgs`, `pkgs-stable` and `pkgs-unstable` for their own system. Feature
selection and inventory remain independent of package contexts.

A provider constructs a value once:

```nix
perSystem = {pkgs, ...}: {
  dotfiles.shared.registry = import ./registry.nix {inherit pkgs;};
};
```

A flake-level consumer requests `flakeContext` or `flakeContexts` in its module
arguments, then selects the shared value:

```nix
registry = flakeContext.registry;
guestPkgs = flakeContexts.aarch64-linux.pkgs;
```

The contexts contain only the values that providers define under
`dotfiles.shared`, and two providers cannot define the same name. A runtime
module's ordinary `pkgs` still follows its host's channel. Package sets with
different pins, overlays or Nixpkgs configuration are distinct resources.
Providers must preserve those distinctions, with explicit variant keys when
necessary.

Selecting a resource leaves unrelated resources unevaluated. Register evaluated
values, not factories that every consumer calls again: Nix shares a value's
evaluation but does not memoise arbitrary function applications. A value that
depends on a single package set belongs in an overlay instead, where the package
set's fixpoint keeps one copy for each set. Host-specific configurations and
fixtures with different inputs still require separate module evaluations.

The option is a declared registry like Den's [quirks], and modules receive it as
one named argument, as Den's [context injection] does for `inputs'`. Den leaves
[package-set reuse] to the configuration. Our adapters already pass shared
packages explicitly and enable Home Manager's `useGlobalPkgs`.

[quirks]:
  https://github.com/denful/den/blob/0f7675b0b789eabe1a62f8a31b5323a7ad3ca5c4/modules/options.nix#L191-L204
[context injection]:
  https://github.com/denful/den/blob/0f7675b0b789eabe1a62f8a31b5323a7ad3ca5c4/modules/aspects/batteries/flake-parts/inputs.nix
[package-set reuse]: https://den.denful.dev/guides/nixpkgs/

## Inventory

`dotfiles.inventorySchema` declares typed data available to every host's
inventory evaluation. Selected features contribute ordinary Nix modules through
`inventory`; the host's `inventoryModule` supplies local overrides.

The evaluator resolves the feature graph first, evaluates each inventory and
then aggregates declarations across all systems. Inventory evaluation receives
host declaration context. It does not receive runtime system configuration, Home
Manager configuration or the global aggregate. Inventory values do not change
feature selection.

Runtime modules receive their host's inventory through `hostInventory`.
Components can aggregate `hostInventories` into their own typed models. A
component gives each host its part of a model through `dotfiles.inventoryViews`:
each entry is a function from a host name to that host's view, and runtime
modules receive their host's views as `inventoryViews`. A view is evaluated only
for the host that receives it.

### AgentsView

AgentsView declares ordinary archives, additional publishers and an optional
server. Work contributes the ordinary archive's local-only policy. Hermes
contributes its independently selected publisher. Shared identity and credential
paths are configured in inventory and forwarded into runtime options. An archive
stays local unless its host declares `archive.publishing.shared.certificate`,
and each publisher declares its own certificate. Runtime modules receive their
host's part of the topology through `inventoryViews.agentsview`.

The normalised topology supplies client configuration, server roles and trust,
embedding requirements and provisioning. Local-only archives need no server;
shared publishers require one server. Multiple servers are rejected. A server
does not need a local user archive.

Provisioning includes desired identities before credentials exist. Optional
server enrolment requires its certificate and password; watcher activation also
requires its private-key entry. The generated provisioning app contains a plan
of paths and identifiers. It does not contain credentials or evaluate runtime
configurations. Certificate writes use an explicit editable checkout path.

### Binary caches

A feature declares each binary cache that its packages come from in
`nix.binaryCaches`, and `flake/nix-policy` owns the schema. A host trusts the
caches in `lib/nix/cache-settings.nix`, which every host uses, and the caches in
its own inventory. The settings for CI and for the remote builder include the
caches from every host's inventory, so CI can substitute what any host needs.

A cache with `requiresCredentials` reaches only the hosts that declare it, and a
workflow that has the credentials adds the cache itself. The publisher's
settings also leave out every cache of another Cupboard tenant, because Nix
netrc credentials apply to a whole host name and the publisher's session
authenticates reads from its own tenant.

## Output collection

`dotfiles.flakeSystem.includes` selects shared components once per supported
system. Each feature declares its shared inclusion beside its output modules.
Hosts independently contribute outputs from their selected features. Framework
modules export native `perSystem` outputs directly; they do not enter the
feature registry or require a shared feature selection.

Ordinary output modules receive `pkgs`, `pkgs-stable`, `system`, `inputs` and
standard module arguments. A context-dependent contribution has an outer
function:

```nix
{
  checks = {hostConfig, homeConfig}: {pkgs, ...}: {
    "example-${hostConfig.name}" = pkgs.runCommandLocal "example" {} ''
      test -n ${pkgs.lib.escapeShellArg homeConfig.home.username}
      touch "$out"
    '';
  };
}
```

Contributions requesting `hostConfig`, `systemConfig` or `homeConfig` are
evaluated for actual hosts on their native systems. Shared contributions are
evaluated against unstable packages and deduplicated by feature identity. Owners
capture other dependencies explicitly in check factories; a check's `config` and
`options` refer to the check-class module system.

Use the [assertion-check constructor] for evaluation-time assertions. It accepts
an `assertions` list with `assertion` and `message` attributes, and an optional
build `script`. Scheduling metadata stays available without evaluating the
assertions; requesting `drvPath` evaluates them. The constructor uses a trivial
builder with no required system features. VM tests keep their own feature
metadata.

[assertion-check constructor]: ../lib/assertion-check.nix

Packages, apps, checks and development shells use flake-parts' native output
types. Legacy packages recursively merge attribute sets, concatenate lists and
reject conflicting scalar values. Specialised adapters project host
configurations, deployment, formatter and installer outputs beside their owners.

### Project shells

Project features contribute Home Manager directory entries with a `shell`
package. Home Manager retains shell outputs through `home.extraDependencies`.
Shells continue to use unstable packages on stable hosts.

Generated `.envrc` files include a stripped derivation fingerprint, load an
ancestor environment, load the host-specific Home Manager shell attribute and
then extend PATH. The host-specific installable regenerates derivation metadata
without retaining `.drv` files in the home closure.

`just refresh-direnvs` refreshes the selected host's caches outside activation.
It detects nix-direnv fallback and reports refresh failures. After a successful
switch and refresh, the update recipe can retire legacy separate shell roots.
Standalone or failed refreshes preserve those roots. The configured checkout
must exist and contain the configuration used for shell loading.

### Installers

The netboot installer and the ISO installer are systems in `dotfiles.systems`,
composed from the `installer.netboot` and `installer.iso` features. Every NixOS
host consumes one instance of each, built for the host's system and channel and
named `<host>-installer`. The ISO adds the host's own system to its instance
with `extendModules`.

Installer payloads target the host's system. ISO assembly uses the build system,
and PXE apps can run on a different system. The installer adapter keeps these
dimensions explicit. Public aliases and publication policy do not depend on
native host-output collection.

## Packages and updates

Every `pkgs/<name>/package.nix` becomes an overlay package and a public package
when available on that platform. Package definitions include maintained changes
to upstream recipes: patches, forks, plugin lists and temporary backports belong
beside their package's tests and updater. A package has one maintained
definition, even when it reuses an upstream recipe.

Overlays compose package sets, import external packages and expose scoped sets
or aliases. Features configure applications and select package options. They do
not define source pins or maintain patches.

Optional `args.nix` functions can request `inputs`, `final`, `prev` and
`upstreamPackageSets`. Pass an `upstreamPackage` argument explicitly from `prev`
when replacing its attribute, so the recipe does not recursively resolve its own
replacement. The loader preserves the resulting upstream `.override` API;
complete local recipes use ordinary `callPackage` argument overrides. A
different source channel or external package input must be selected explicitly.

`upstreamPackageSets` contains the `nixpkgs` and `nixpkgs-stable` package sets
for the package's system, without this repository's overlays. Overlays are
imported for each system, and an overlay that needs the same sets requests
`upstreamPackageSetsFor` and calls it with `final`. A nested package set for
another platform, such as one in `pkgsCross`, gets an evaluation error, not
another system's sets. Take upstream packages from these sets. An input's
`legacyPackages` reads Nixpkgs configuration and overlays from the user's
environment during impure evaluation.

`passthru.tests` exports checks as `<package>-<test>`. `passthru.slowTests`
exports `legacyPackages.<system>.slowChecks`. The router filters availability
and rejects flattened-name collisions. The inherited Caddy, LibreChat, Podman
and Starship VM suites use `slowTests`; their focused package and updater checks
remain normal checks. On the Linux validation system, CI builds slow suites and
the `local-packages` aggregate of discovered local packages. A package can set
`passthru.ci.aggregatePackage` to build a smaller variant in that aggregate. The
individual package output still provides the full package.

Use `lib/integration.nix` for integration tests. The VM runner starts a NixOS
machine without a network interface apart from loopback. The sandbox runner
executes shell commands in a Nix build. Both run the optional `install` and
`populate` steps before `verify null`. If the scenario defines `restart`, the
runner verifies the state again after the restart.

To test upgrades, expose `scenario`, `clean` and `upgradeFrom` in
`passthru.integration` and register `clean` in `passthru.tests`. The scenario
opts in by defining `populate`. It also supplies the package version and an
`install` step that can replace an existing installation. See
`pkgs/unifi-os-server-image/test.nix`.

Run `./scripts/test-upgrades.bash BASE [CANDIDATE]` with Git revisions. The
candidate defaults to `HEAD`. Pull requests and merge groups compare the base
with the proposed merge. Each revision uses its own lock file and the secrets
stub. The runner selects packages from the base when their clean test derivation
changes. Pass the same revision twice to test every opted-in package against
itself.

The candidate's `upgradeFrom` runs the base scenario in a fresh VM or sandbox,
then installs the candidate over the populated state. Only the base runs
`populate`. The candidate's `verify` receives the previous version, including
after a restart. Any data migration belongs in the normal installation path.

Each package declares `passthru.maintenance.source`: `input`, `release`, `pin`,
`repository` or `derived`. Input-following packages specify `inputs`; derived
packages specify provider packages in `dependencies`. Manual pins require a
`reason`. Temporary changes also specify `temporary = true` and a `retirement`
condition. Shared package builders and local updater generators can declare this
policy for their package family. An inherited upstream updater does not
establish a local policy. Coverage checks validate both package channels.

`passthru.updateScript` is an explicitly selected local executable or `null`.
The normal `update-<name>` app may advance locally controlled pins and must
regenerate the associated derived files. Packages with
`maintenance.refresh = true` also accept `--refresh`: the operation keeps
locally controlled source pins and regenerates their derived files.
`maintenance.refreshInputs` lists any flake inputs that affect the refresh and
that `maintenance.inputs` does not already list. Caddy uses this mode to
regenerate its plugin-source hashes for both package channels in
`maintenance.inputs`. Its plugin pins advance only during a normal update. The
updaters of pnpm packages and Pi extensions also accept `--maintain-lockfile`
for lock-file maintenance. A normal pnpm relock keeps every locked version that
still satisfies its range, and a normal Pi extension update leaves the lockfile
alone until the extension has a new release. In this mode, every dependency,
direct and transitive, moves to the newest version that its range allows.
`update-all --maintain-lockfiles` passes the flag to each updater whose
`maintenance.lockfileMaintenance` is true and runs the other updaters as usual.
The scheduled dependency update workflow uses it on Tuesdays.

Generic Nix updaters read their package from
`legacyPackages.<system>.localPackages`, which contains every local package for
the host's system. `packages.<system>` leaves out packages that are unavailable
on that system. A Linux-only package can therefore update and refresh its hashes
on a Darwin host, because the fixed-output derivations that the updater builds
have the same hash on every system. Script updaters receive the same attribute
path in `LOCAL_PACKAGES_ATTR`.

`update-plan` orders maintenance through the derivation graph. An explicit
`maintenance.dependencies` list replaces inferred build ordering when source
maintenance has a different order. LaraPaper's derived web-library pins follow
its selected composer source, although the final application includes those
libraries. `update-all --refresh` runs all registered refresh operations.

The shared `update-runner` resolves each executable against the current tree. It
reuses updater metadata and the maintenance plan until an update, refresh or
rollback changes that tree. The runner snapshots operation-owned files and
restores failed updates within their ownership scopes. Local updates refuse
pre-existing staged or unstaged changes in those paths. CI stages only accepted
changes.

The dependency update workflow runs daily at 05:00 UTC and can also be started
manually. It checks for a clean checkout once, relocks flake inputs and
refreshes affected packages, then runs package upgrades against that same
checkout. Both phases contribute to one pull request. A manual run can opt in to
lockfile maintenance.

Flake updates first try to relock all requested inputs in one batch. The runner
compares the two lock graphs, including transitive inputs and `follows`
references. It refreshes packages that use a changed input and their dependents
in maintenance order, then runs the full evaluation gate once for the batch. If
relocking, refresh or evaluation fails, the runner restores the batch and
retries each half in order. It preserves accepted changes when a later batch
fails. `lanzaboote` and `nixpkgs-measured-boot` are never split because their
integration requires matching revisions.

A package update refreshes dependent local packages before acceptance. A failed
updater or required refresh restores that candidate immediately. A single
updater evaluates its package and its dependents before refreshing them, and
runs the full evaluation gate before acceptance.

When running several updaters, the runner treats them as one batch. `update-all`
runs every updater, or only the updaters named on its command line, and `--jobs`
sets how many updaters run at the same time. An updater waits for its providers
in the batch, updaters with overlapping paths never run together, and an input
updater runs alone. Updaters evaluate the working tree while others write to it,
so an updater that fails alongside another one runs again alone, and only that
failure counts. The runner skips dependents of failed providers. After the
updates, it evaluates the changed packages and their dependents, then refreshes
each dependent once. It runs the full evaluation gate once if any files changed.
The package evaluation covers only packages that the host's system provides; the
full gate covers the rest. If an evaluation or a refresh fails, the runner
restores the batch and retries each half in order. Commands report all failures
and exit nonzero if any update failed. The evaluation gate only evaluates
derivation paths. CI builds packages separately.

Progress and diagnostics from an updater go to stderr, and its exit status
decides whether it succeeded. An updater can write a short explanation of a
failure to stdout, which the runner reports as the failure's message. The runner
ignores stdout from a successful run.

The runner records the standard output and standard error of every command that
it runs for an updater or an input, and still copies the standard error to the
job log as it arrives. In CI it also writes the complete output of each attempt
to logs, which the workflow uploads as an artefact, and a job summary with the
end of that output for every attempt. The pull request body lists the updated
names and gives each failure a one-line headline, with links to the run and the
artefact. Actions masks secrets only in the job log, so the runner replaces
token-shaped strings in everything that it writes.

Dependency updates exercise package tests and explicitly included shared feature
checks, even without a selecting host.

### Renovate

`.github/renovate.json5` configures the self-hosted Renovate that runs from the
workflow in the [underwhelmingperformance/.github][renovate-workflow]
repository. Here it uses the GitHub Actions, PEP 621, npm and regex managers.
The nix manager is disabled because flake.lock needs the private `secrets`
input, and bundler is disabled because Renovate cannot regenerate
`pkgs/trmnl-liquid-cli/gemset.nix`.

Renovate's own pnpm relock cannot install the local npm packages from
`.nix-providers` or refresh the Nix dependency hashes. For npm updates, Renovate
skips that relock and runs `.github/renovate-post-upgrade.bash`, which runs the
updater of each package whose package.json or pnpm-workspace.yaml changed.
Self-hosted Renovate runs the script only when its global `allowedCommands`
allows it.

Renovate bumps registry dependencies. The dependency update workflow runs the
package updaters, which relock a package after a local provider changes, and
once a week it also maintains the pnpm lockfiles. The two open separate
branches, so a Renovate branch and the dependency update branch can both relock
the same package. Both change its pnpm-lock.yaml and its dependency hash, so the
branch that merges second can conflict. Renovate rebases its branch and runs the
updater again. The workflow recreates its branch from main on its next run.

[renovate-workflow]:
  https://github.com/underwhelmingperformance/.github/blob/main/.github/workflows/renovate.yml

## Validation and public interfaces

`just check` runs the evaluation gate with import from derivation disabled,
evaluates all supported systems and builds native checks. The `evaluation`
output groups Cupboard targets into shards. The inventory lists each target
without forcing its derivation path. The gate compares the completed shards with
that inventory, then evaluates the checks outside the Cupboard plan.

Cupboard schedules checks according to platform, required system features and
each check's `passthru.ci` policy, which `lib/ci.nix` defines. Host-evaluation
checks remain lazy during planning. A CI job without access to the private
secrets input builds every target against the stub in `flake/secrets-stub`,
which `lib/secrets.nix` describes.

The public API includes configuration outputs, package/app/check outputs,
formatter, deployment, Cupboard targets, updater metadata and rendered Nix
configuration. `hosts` contains only system strings and resolved feature names;
`username` supports repository commands. Rich host records, feature modules,
inventory and the cache-setting module remain internal.
