import argparse
import json
import os
import stat
import subprocess
import sys
from collections.abc import Callable, Iterable
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, wait
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Protocol, TypedDict


class Operation(TypedDict):
    refresh: bool
    paths: list[str]
    program: str
    input: str | None
    lockfileMaintenance: bool
    available: bool


class MaintenancePlan(TypedDict):
    order: list[str]
    refreshOrder: list[str]
    dependencies: dict[str, list[str]]
    inputDependencies: dict[str, list[str] | None]


@dataclass(frozen=True)
class Outcome:
    name: str
    status: int = 0
    message: str = ""
    changed: bool = False


@dataclass(frozen=True)
class InputAttempt:
    outcome: Outcome
    updated_inputs: frozenset[str] = frozenset()


@dataclass(frozen=True)
class PackageUpdate:
    name: str
    args: list[str]
    providers: list[str]


@dataclass(frozen=True)
class Task:
    update: PackageUpdate
    # The tasks in the same stage that must finish before this one starts.
    after: frozenset[str]
    alone: bool = False


def skipped(update: PackageUpdate, failed: set[str]) -> Outcome | None:
    providers = failed.intersection(update.providers)
    if not providers:
        return None
    return Outcome(
        update.name,
        1,
        "Skipped because a required provider failed: "
        + ", ".join(sorted(providers))
        + ".",
    )


def overlaps(left: list[str], right: Iterable[str]) -> bool:
    return any(
        a.parts[: len(b.parts)] == b.parts or b.parts[: len(a.parts)] == a.parts
        for a in map(Path, left)
        for b in map(Path, right)
    )


class DirtyPathsError(ValueError):
    def __init__(self, paths: list[str]) -> None:
        listing = "".join(f"{path}\n" for path in paths)
        super().__init__(
            f"Commit or stash changes in update-owned paths first:\n{listing}"
        )
        self.paths = paths


def git(root: Path, *args: str) -> str:
    return subprocess.check_output(["git", "-C", str(root), *args], text=True)


def files(root: Path, scopes: list[str], *, indexed: bool = False) -> set[str]:
    args = ["ls-files", "-z", "--cached"]
    if not indexed:
        args += ["--others", "--exclude-standard"]
    return set(filter(None, git(root, *args, "--", *scopes).split("\0")))


def require_clean(root: Path, scopes: list[str]) -> None:
    dirty: set[str] = set()
    for staged in ([], ["--cached"]):
        listing = git(root, "diff", *staged, "--name-only", "-z", "--", *scopes)
        dirty.update(filter(None, listing.split("\0")))
    if dirty:
        raise DirtyPathsError(sorted(dirty))


@dataclass(frozen=True)
class Entry:
    mode: int
    data: bytes | None
    target: str | None

    @classmethod
    def read(cls, path: Path) -> "Entry":
        mode = path.lstat().st_mode
        return cls(
            mode,
            None if stat.S_ISLNK(mode) else path.read_bytes(),
            os.readlink(path) if stat.S_ISLNK(mode) else None,
        )

    def restore(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.is_symlink() or path.is_file():
            path.unlink()
        if self.target is not None:
            path.symlink_to(self.target)
            return
        if self.data is None:
            raise ValueError(f"Missing snapshot contents for {path}")
        path.write_bytes(self.data)
        path.chmod(stat.S_IMODE(self.mode))


class Snapshot:
    def __init__(self, root: Path, scopes: list[str]) -> None:
        if not scopes or any(
            Path(scope).is_absolute() or ".." in Path(scope).parts for scope in scopes
        ):
            raise ValueError("Update ownership must use repository-relative paths.")
        self.root = root
        self.scopes = scopes
        self.indexed = files(root, scopes, indexed=True)
        self.entries = {
            name: Entry.read(root / name)
            for name in files(root, scopes)
            if (root / name).is_file() or (root / name).is_symlink()
        }

    def changed_files(self) -> list[str]:
        current = files(self.root, self.scopes)
        changed = []
        for name in current | self.entries.keys():
            path = self.root / name
            entry = Entry.read(path) if path.is_file() or path.is_symlink() else None
            if entry != self.entries.get(name):
                changed.append(name)
        return sorted(changed)

    def include_new_files(self) -> None:
        new = sorted(
            files(self.root, self.scopes)
            - self.entries.keys()
            - files(self.root, self.scopes, indexed=True)
        )
        if new:
            git(self.root, "add", "--intent-to-add", "--", *new)

    def discard_removed_new_files(self) -> None:
        removed = sorted(
            name
            for name in files(self.root, self.scopes, indexed=True) - self.indexed
            if not os.path.lexists(self.root / name)
        )
        if removed:
            git(self.root, "update-index", "--force-remove", "--", *removed)

    def restore(self) -> None:
        added_index = files(self.root, self.scopes, indexed=True) - self.indexed
        if added_index:
            git(self.root, "update-index", "--force-remove", "--", *sorted(added_index))
        for name in files(self.root, self.scopes) - self.entries.keys():
            path = self.root / name
            if path.is_file() or path.is_symlink():
                path.unlink()
        for name, entry in self.entries.items():
            entry.restore(self.root / name)


type LockReference = str | list[str]


class LockNode(TypedDict, total=False):
    inputs: dict[str, LockReference]


@dataclass(frozen=True)
class LockGraph:
    nodes: dict[str, LockNode]
    root: str

    @classmethod
    def read(cls, path: Path) -> "LockGraph":
        try:
            lock = json.loads(path.read_bytes())
            return cls(lock["nodes"], lock["root"])
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise ValueError(f"Could not read {path.name}: {error}") from error

    def inputs(self, node: str) -> dict[str, LockReference]:
        return self.nodes[node].get("inputs", {})

    def resolve(self, reference: LockReference) -> str:
        if isinstance(reference, str):
            return reference

        # A follows path starts at the root, even on a nested node.
        node = self.root
        for name in reference:
            node = self.resolve(self.inputs(node)[name])
        return node

    def equivalent(
        self,
        other: "LockGraph",
        left: LockReference,
        right: LockReference,
        *,
        follow_aliases: bool,
    ) -> bool:
        pending = [(left, right)]
        seen: set[tuple[str, str]] = set()
        while pending:
            left_ref, right_ref = pending.pop()
            if not follow_aliases and (
                isinstance(left_ref, list) or isinstance(right_ref, list)
            ):
                if left_ref != right_ref:
                    return False
                continue

            left_node, right_node = self.resolve(left_ref), other.resolve(right_ref)
            pair = (left_node, right_node)
            if pair in seen:
                continue
            seen.add(pair)
            old = {
                key: value
                for key, value in self.nodes[left_node].items()
                if key != "inputs"
            }
            new = {
                key: value
                for key, value in other.nodes[right_node].items()
                if key != "inputs"
            }
            old_inputs, new_inputs = self.inputs(left_node), other.inputs(right_node)
            if old != new or old_inputs.keys() != new_inputs.keys():
                return False
            pending.extend(
                (reference, new_inputs[name]) for name, reference in old_inputs.items()
            )
        return True

    def changes(self, other: "LockGraph", *, follow_aliases: bool = True) -> set[str]:
        before, after = self.inputs(self.root), other.inputs(other.root)
        return (before.keys() ^ after.keys()) | {
            name
            for name in before.keys() & after.keys()
            if not self.equivalent(
                other, before[name], after[name], follow_aliases=follow_aliases
            )
        }


def input_groups(lock: dict, requested: list[str]) -> list[list[str]]:
    roots = lock["nodes"][lock.get("root", "root")]["inputs"]
    coupled = ["lanzaboote", "nixpkgs-measured-boot"]
    groups: list[list[str]] = []
    for name in requested or sorted(roots):
        if name not in roots:
            raise ValueError(f"Unknown flake input: {name}")
        while isinstance(roots[name], list):
            name = roots[name][0]
        group = (
            coupled
            if name in coupled and all(member in roots for member in coupled)
            else [name]
        )
        if group not in groups:
            groups.append(group)
    return groups


def render(outcomes: list[Outcome]) -> str:
    sections = [
        (
            "Updated",
            [result for result in outcomes if result.status == 0 and result.changed],
        ),
        (
            "Update notices",
            [result for result in outcomes if result.status == 0 and result.message],
        ),
        (
            "Failed or skipped updates",
            [result for result in outcomes if result.status != 0],
        ),
    ]
    lines: list[str] = []
    for title, results in sections:
        if not results:
            continue
        if lines:
            lines.append("")
        lines += [f"## {title}", ""]
        for result in results:
            lines.append(f"- {result.name}")
            if result.message:
                lines += [f"  > {line}" for line in result.message.strip().splitlines()]
    return "\n".join(lines) + "\n" if lines else "No updates were needed.\n"


class Executor(Protocol):
    def run(self, args: list[str]) -> subprocess.CompletedProcess[str]: ...


class Evaluator(Protocol):
    def tree(self) -> bool:
        """Whether every host and CI target evaluates."""
        ...

    def packages(self, names: list[str]) -> bool:
        """Whether the named packages evaluate on the runner's system."""
        ...


class NixEvaluator:
    """Evaluates through `scripts/check-evaluation.bash`, which applies the
    repository's evaluation policy."""

    def __init__(self, executor: Executor, system: str) -> None:
        self.executor = executor
        self.system = system

    def tree(self) -> bool:
        result = self.executor.run(["bash", "scripts/check-evaluation.bash"])
        return result.returncode == 0

    def packages(self, names: list[str]) -> bool:
        attributes = " ".join(json.dumps(name) for name in names)
        result = self.executor.run(
            [
                "bash",
                "scripts/check-evaluation.bash",
                "--json",
                f".#packages.{self.system}",
                "--apply",
                f"packages: map (name: packages.${{name}}.drvPath) [ {attributes} ]",
            ]
        )
        return result.returncode == 0


class Processes:
    def __init__(self, root: Path) -> None:
        self.root = root

    def run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        print("+ " + " ".join(args), file=sys.stderr)
        return subprocess.run(
            args, cwd=self.root, stdout=subprocess.PIPE, text=True, check=False
        )


class Runner:
    def __init__(
        self,
        root: Path,
        system: str,
        executor: Executor,
        *,
        stage: bool,
        jobs: int = 1,
        evaluator: Evaluator | None = None,
    ) -> None:
        if jobs < 1:
            raise ValueError("The number of jobs must be at least 1.")
        self.root = root
        self.system = system
        self.executor = executor
        self.evaluator = evaluator or NixEvaluator(executor, system)
        self.stage = stage
        self.jobs = jobs
        self.outcomes: list[Outcome] = []
        self._metadata: dict[str, Operation] | None = None
        self._plan: MaintenancePlan | None = None

    def metadata(self) -> dict[str, Operation]:
        if self._metadata is not None:
            return self._metadata
        result = self.executor.run(
            ["nix", "eval", "--json", f".#legacyPackages.{self.system}.updaterMetadata"]
        )
        if result.returncode:
            raise ValueError("Could not evaluate updater metadata.")
        metadata: dict[str, Operation] = json.loads(result.stdout)
        self._metadata = metadata
        return metadata

    def plan(self) -> MaintenancePlan:
        if self._plan is not None:
            return self._plan
        result = self.executor.run(["nix", "run", ".#update-plan", "--", "describe"])
        if result.returncode:
            raise ValueError("Could not determine maintenance order.")
        plan: MaintenancePlan = json.loads(result.stdout)
        self._plan = plan
        return plan

    def invalidate(self) -> None:
        self._metadata = None
        self._plan = None

    def restore(self, snapshot: Snapshot) -> None:
        self.invalidate()
        snapshot.restore()

    def include_changes(self, snapshot: Snapshot) -> list[str]:
        changed = snapshot.changed_files()
        if changed:
            self.invalidate()
            snapshot.include_new_files()
        return changed

    def evaluate(self) -> bool:
        return self.evaluator.tree()

    def evaluate_packages(self, names: Iterable[str]) -> bool:
        metadata = self.metadata()
        selected = set(names)
        missing = sorted(selected - metadata.keys())
        if missing:
            raise ValueError(
                "The updater metadata no longer lists: " + ", ".join(missing)
            )
        available = sorted(name for name in selected if metadata[name]["available"])
        return not available or self.evaluator.packages(available)

    def execute(self, name: str, args: list[str]) -> Outcome:
        return self.updater(name, args, self.metadata()[name])()

    def updater(
        self, name: str, args: list[str], operation: Operation
    ) -> Callable[[], Outcome]:
        """Returns a function that runs the updater. The function uses no runner
        state, so a worker thread can call it while the main thread replaces the
        metadata cache and writes the index."""
        if "--refresh" in args and not operation["refresh"]:
            return lambda: Outcome(name, 1, "This updater does not support --refresh.")
        program = operation["program"]
        return lambda: self._run_updater(name, program, args)

    def _run_updater(self, name: str, program: str, args: list[str]) -> Outcome:
        result = self.executor.run(
            [
                "nix",
                "build",
                "--no-link",
                "--print-out-paths",
                f".#legacyPackages.{self.system}.updaterScripts.{name}",
            ]
        )
        if result.returncode:
            return Outcome(
                name, result.returncode, "Could not build the updater executable."
            )
        paths = result.stdout.strip().splitlines()
        if len(paths) != 1:
            return Outcome(name, 1, "Expected one updater executable output.")
        try:
            result = self.executor.run([str(Path(paths[0]) / "bin" / program), *args])
        except OSError as error:
            return Outcome(name, 1, f"Could not run the updater: {error}")
        message = result.stdout.strip()
        if result.returncode and not message:
            message = f"Updater exited with status {result.returncode}; see the diagnostic logs."
        return Outcome(name, result.returncode, message)

    def accept(self, snapshot: Snapshot, changed: list[str]) -> None:
        snapshot.include_new_files()
        snapshot.discard_removed_new_files()
        if self.stage and changed:
            git(self.root, "add", "--", *changed)

    def dependent_refreshes(self, name: str) -> list[str]:
        return self.refreshes_for([name])

    def refreshes_for(self, changed: Iterable[str]) -> list[str]:
        plan = self.plan()
        names = set(changed)
        return [
            other
            for other in plan["refreshOrder"]
            if names.intersection(plan["dependencies"][other])
        ]

    def input_refreshes(self, changed: set[str]) -> list[str]:
        plan = self.plan()
        order = plan["refreshOrder"]
        inputs = plan.get("inputDependencies")
        if inputs is None:
            return order

        affected = {
            name
            for name, dependencies in inputs.items()
            if dependencies is None or changed.intersection(dependencies)
        }
        return [
            name
            for name in order
            if name in affected or affected.intersection(plan["dependencies"][name])
        ]

    def refresh(self, names: list[str]) -> list[Outcome]:
        results: list[Outcome] = []
        for name in names:
            snapshot = Snapshot(self.root, self.metadata()[name]["paths"])
            result = self.execute(name, ["--refresh"])
            results.append(result)
            if result.status:
                break
            self.include_changes(snapshot)
        return results

    def update_inputs(self, groups: list[list[str]]) -> None:
        if not groups:
            return

        attempt = self._attempt_inputs([name for group in groups for name in group])
        result = attempt.outcome
        if len(groups) == 1:
            self.outcomes.append(result)
            return
        if result.status:
            print(
                f"Splitting failed batch of {len(groups)} input groups: {result.message}",
                file=sys.stderr,
            )
            middle = len(groups) // 2
            self.update_inputs(groups[:middle])
            self.update_inputs(groups[middle:])
            return

        updated = [
            Outcome(", ".join(group), changed=True)
            for group in groups
            if attempt.updated_inputs.intersection(group)
        ]
        if not updated:
            self.outcomes.append(result)
            return
        self.outcomes.extend(updated)
        if result.message:
            self.outcomes.append(Outcome(result.name, message=result.message))

    def input_transaction(
        self,
        group: list[str],
        updater: str | None = None,
        args: list[str] | None = None,
        *,
        finalize: bool = True,
    ) -> Outcome:
        return self._attempt_inputs(group, updater, args, finalize=finalize).outcome

    def _attempt_inputs(
        self,
        inputs: list[str],
        updater: str | None = None,
        args: list[str] | None = None,
        *,
        finalize: bool = True,
    ) -> InputAttempt:
        metadata = self.metadata()
        scopes = ["flake.lock", "flake.nix"] + [
            path
            for operation in metadata.values()
            if operation["refresh"]
            for path in operation["paths"]
        ]
        snapshot = Snapshot(self.root, sorted(set(scopes)))
        name = ", ".join(inputs)
        try:
            lock = self.root / "flake.lock"
            before = LockGraph.read(lock)
            result = (
                self.execute(updater, args or [])
                if updater
                else self.executor.run(["nix", "flake", "update", *inputs])
            )
            status = result.status if isinstance(result, Outcome) else result.returncode
            message = (
                result.message if isinstance(result, Outcome) else result.stdout.strip()
            )
            if status:
                raise ValueError(
                    message or "The input could not be relocked; see diagnostic logs."
                )
            changed_files = self.include_changes(snapshot)
            if not changed_files:
                return InputAttempt(Outcome(name, message=message))
            after = LockGraph.read(lock)
            changed_inputs = before.changes(after)
            names = (
                self.plan()["refreshOrder"]
                if not changed_inputs and "flake.nix" in changed_files
                else self.input_refreshes(changed_inputs)
            )
            refreshed = self.refresh(names)
            failed = next((result for result in refreshed if result.status), None)
            if failed:
                raise ValueError(f"{failed.name}: {failed.message}")
            if finalize and not self.evaluate():
                raise ValueError(
                    "The candidate input update failed the no-build evaluation gate."
                )
            updated_inputs = frozenset(before.changes(after, follow_aliases=False))
            changed = snapshot.changed_files()
            if finalize:
                self.accept(snapshot, changed)
            self.outcomes.extend(result for result in refreshed if result.message)
            return InputAttempt(
                Outcome(name, message=message, changed=bool(changed)), updated_inputs
            )
        except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
            self.restore(snapshot)
            return InputAttempt(Outcome(name, 1, str(error)))

    def package_transaction(
        self, name: str, args: list[str], *, finalize: bool = True
    ) -> Outcome:
        metadata = self.metadata()
        operation = metadata[name]
        if operation["input"] is not None:
            lock = json.loads((self.root / "flake.lock").read_text())
            group = input_groups(lock, [operation["input"]])[0]
            return self.input_transaction(group, name, args, finalize=finalize)
        dependents = self.dependent_refreshes(name)
        scopes = operation["paths"] + [
            path for dependent in dependents for path in metadata[dependent]["paths"]
        ]
        snapshot = Snapshot(self.root, sorted(set(scopes)))
        refreshed: list[Outcome] = []
        try:
            result = self.execute(name, args)
            if result.status:
                self.restore(snapshot)
                return result
            if self.include_changes(snapshot):
                if not self.evaluate_packages([name, *dependents]):
                    raise ValueError("The candidate package update failed to evaluate.")
                refreshed = self.refresh(dependents)
                failed = next(
                    (refresh for refresh in refreshed if refresh.status), None
                )
                if failed:
                    raise ValueError(f"{failed.name}: {failed.message}")
                if finalize and not self.evaluate():
                    raise ValueError(
                        "The candidate package update failed the no-build evaluation gate."
                    )
            changed = snapshot.changed_files()
            if finalize:
                self.accept(snapshot, changed)
            self.outcomes.extend(refresh for refresh in refreshed if refresh.message)
            return Outcome(name, message=result.message, changed=bool(changed))
        except (ValueError, OSError, subprocess.CalledProcessError) as error:
            self.restore(snapshot)
            return Outcome(name, 1, str(error))

    def _run_packages(self, updates: list[PackageUpdate], failed: set[str]) -> None:
        for update in updates:
            result = skipped(update, failed) or self.package_transaction(
                update.name, update.args
            )
            if result.status:
                failed.add(update.name)
            self.outcomes.append(result)

    def _attempt_packages(
        self, updates: list[PackageUpdate], failed: set[str]
    ) -> str | None:
        """Runs the updates as one batch, up to `jobs` at a time. Each package
        that depends on a changed package is refreshed once, after all the
        updates. The changed packages are evaluated before the refreshes and
        the whole tree after them."""
        metadata = self.metadata()
        selected = {update.name for update in updates}
        has_input = any(metadata[name]["input"] is not None for name in selected)
        scopes = {"flake.lock", "flake.nix"} if has_input else set()
        scopes.update(
            path
            for name, operation in metadata.items()
            if name in selected or operation["refresh"]
            for path in operation["paths"]
        )
        snapshot = Snapshot(self.root, sorted(scopes))
        outcome_start = len(self.outcomes)
        batch_failed = failed.copy()
        accepted = False
        try:
            results = Stage(self, updates, batch_failed, refresh=False).run()
            # An input update has already refreshed the packages that use the
            # input.
            changed_names = [
                update.name
                for update in updates
                if results[update.name].changed
                and metadata[update.name]["input"] is None
            ]
            # A package that the batch refreshed has already seen its
            # providers' updates, because it waited for them. A failed refresh
            # has been restored, so it must run again.
            refreshed_in_batch = {
                update.name
                for update in updates
                if update.args == ["--refresh"] and not results[update.name].status
            }
            refreshes = [
                name
                for name in self.refreshes_for(changed_names)
                if name not in refreshed_in_batch
            ]
            if changed_names and not self.evaluate_packages(
                [*changed_names, *refreshes]
            ):
                raise ValueError("The package batch failed to evaluate.")
            dependencies = self.plan()["dependencies"]
            refreshed = Stage(
                self,
                [
                    PackageUpdate(name, ["--refresh"], dependencies[name])
                    for name in refreshes
                ],
                set(),
                refresh=True,
            ).run()
            changed = snapshot.changed_files()
            if changed and not self.evaluate():
                raise ValueError(
                    "The package batch failed the no-build evaluation gate."
                )
            self.accept(snapshot, changed)
            # A refresh that failed or was skipped in the update stage has now
            # succeeded, so its refresh outcome replaces the earlier one.
            retried = {
                update.name
                for update in updates
                if update.args == ["--refresh"]
                and results[update.name].status
                and update.name in refreshes
            }
            batch_failed.difference_update(retried)
            self.outcomes.extend(
                refreshed[update.name]
                if update.name in retried
                else results[update.name]
                for update in updates
            )
            self.outcomes.extend(
                refreshed[name]
                for name in refreshes
                if name not in retried and refreshed[name].message
            )
            accepted = True
        except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
            return str(error)
        finally:
            if not accepted:
                self.restore(snapshot)
                del self.outcomes[outcome_start:]
        failed.update(batch_failed)
        return None

    def _update_packages(self, updates: list[PackageUpdate], failed: set[str]) -> None:
        if len(updates) <= 1:
            self._run_packages(updates, failed)
            return

        error = self._attempt_packages(updates, failed)
        if error is None:
            return
        print(
            f"Splitting failed batch of {len(updates)} package updates: {error}",
            file=sys.stderr,
        )
        middle = len(updates) // 2
        self._update_packages(updates[:middle], failed)
        self._update_packages(updates[middle:], failed)

    def packages(
        self,
        refresh: bool,
        maintain_lockfiles: bool = False,
        names: list[str] | None = None,
    ) -> None:
        """Runs every updater in maintenance order, or only the updaters in
        `names`."""
        plan = self.plan()
        metadata = self.metadata()
        order = plan["refreshOrder" if refresh else "order"]
        if names:
            unknown = sorted(set(names) - metadata.keys())
            if unknown:
                raise ValueError("Unknown updaters: " + ", ".join(unknown))
            missing = sorted(set(names) - set(order))
            if missing:
                reason = (
                    "These updaters do not support --refresh: "
                    if refresh
                    else "The maintenance plan does not list these updaters: "
                )
                raise ValueError(reason + ", ".join(missing))
            order = [name for name in order if name in names]
        updates = []
        for name in order:
            if refresh:
                args = ["--refresh"]
            elif maintain_lockfiles and metadata[name]["lockfileMaintenance"]:
                args = ["--maintain-lockfile"]
            else:
                args = []
            updates.append(PackageUpdate(name, args, plan["dependencies"][name]))
        self._update_packages(updates, set())


@dataclass(frozen=True)
class Running:
    task: Task
    paths: list[str]
    snapshot: Snapshot


class Stage:
    """Runs a list of updates in parallel, up to the runner's `jobs` at a time.

    An update starts after its providers in the list have finished, and never
    while an update with overlapping paths runs. An input update changes
    flake.lock and refreshes the packages that use the input, so it runs alone,
    after every update before it in the list.

    Only the main thread reads the metadata and writes the index. The worker
    threads only run updater processes. When an update fails, the stage
    restores the files that the update owns. In a refresh stage, the first
    failure also stops the stage, and `run` raises `ValueError` when the
    running refreshes have finished.

    Updaters evaluate the working tree while other updaters rewrite their own
    files in it, so an evaluation can read a partly written file. An update
    that fails after running alongside another one therefore runs again alone,
    and only the failure of that run counts. For the same reason, the stage
    reloads the metadata only while no update runs."""

    def __init__(
        self,
        runner: Runner,
        updates: list[PackageUpdate],
        failed: set[str],
        *,
        refresh: bool,
    ) -> None:
        names = {update.name for update in updates}
        self.runner = runner
        self.failed = failed
        self.refresh = refresh
        self.pending = [
            Task(update, frozenset(names.intersection(update.providers)))
            for update in updates
        ]
        self.results: dict[str, Outcome] = {}
        self.running: dict[Future[Outcome], Running] = {}
        # The running updates that have run alongside another update.
        self.concurrent: set[str] = set()
        self.stopped: Outcome | None = None
        self.metadata = runner.metadata()

    def _operation(self, name: str) -> Operation:
        if not self.running:
            self.metadata = self.runner.metadata()
        return self.metadata[name]

    def run(self) -> dict[str, Outcome]:
        with ThreadPoolExecutor(max_workers=self.runner.jobs) as pool:
            while self.running or (self.pending and self.stopped is None):
                started = self.stopped is None and self._start(pool)
                if not self.running:
                    if not started and self.pending and self.stopped is None:
                        raise ValueError(
                            "Could not order the updates: "
                            + ", ".join(task.update.name for task in self.pending)
                        )
                    continue

                done, _ = wait(self.running, return_when=FIRST_COMPLETED)
                for future in done:
                    self._finish(self.running.pop(future), future.result())

        if self.stopped is not None:
            raise ValueError(f"{self.stopped.name}: {self.stopped.message}")
        return self.results

    def _start(self, pool: ThreadPoolExecutor) -> bool:
        started = False
        if any(running.task.alone for running in self.running.values()):
            return started
        for task in list(self.pending):
            if len(self.running) >= self.runner.jobs:
                break
            if task.alone and self.running:
                break
            if not task.after <= self.results.keys():
                continue

            update = task.update
            skip = None if self.refresh else skipped(update, self.failed)
            if skip:
                self.pending.remove(task)
                self._record(update.name, skip)
                started = True
                continue

            operation = self._operation(update.name)
            if operation["input"] is not None:
                if self.running:
                    break
                self.pending.remove(task)
                # The outcome is named after the relocked input group, which
                # can differ from the updater's name.
                self._record(
                    update.name,
                    self.runner.package_transaction(
                        update.name, update.args, finalize=False
                    ),
                )
                started = True
                continue

            paths = operation["paths"]
            busy = [path for running in self.running.values() for path in running.paths]
            if overlaps(paths, busy):
                continue

            if self.running:
                self.concurrent.add(update.name)
                self.concurrent.update(
                    running.task.update.name for running in self.running.values()
                )
            snapshot = Snapshot(self.runner.root, paths)
            future = pool.submit(
                self.runner.updater(update.name, update.args, operation)
            )
            self.running[future] = Running(task, paths, snapshot)
            self.pending.remove(task)
            started = True
            if task.alone:
                break
        return started

    def _finish(self, running: Running, result: Outcome) -> None:
        name = running.task.update.name
        concurrent = name in self.concurrent
        self.concurrent.discard(name)
        if result.status and concurrent:
            print(
                f"Retrying {name} alone because it failed alongside other updaters.",
                file=sys.stderr,
            )
            self.runner.restore(running.snapshot)
            self.pending.insert(0, replace(running.task, alone=True))
            return

        if result.status:
            self.runner.restore(running.snapshot)
            self._record(name, result)
            return

        changed = self.runner.include_changes(running.snapshot)
        self._record(name, Outcome(name, message=result.message, changed=bool(changed)))

    def _record(self, name: str, result: Outcome) -> None:
        self.results[name] = result
        if not result.status:
            return

        self.failed.add(name)
        if self.refresh and self.stopped is None:
            self.stopped = result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--system", required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ["package", "packages", "inputs", "combined"]:
        subparser = commands.add_parser(command)
        subparser.add_argument("--stage", action="store_true")
        if command == "package":
            subparser.add_argument("name")
            subparser.add_argument("arguments", nargs=argparse.REMAINDER)
        if command in {"packages", "combined"}:
            modes = subparser.add_mutually_exclusive_group()
            if command == "packages":
                modes.add_argument("--refresh", action="store_true")
            modes.add_argument("--maintain-lockfiles", action="store_true")
            subparser.add_argument(
                "--jobs",
                type=int,
                default=1,
                help="how many package updaters to run at the same time",
            )
        if command in {"inputs", "packages"}:
            subparser.add_argument("names", nargs="*")
    arguments = parser.parse_args()
    try:
        root = Path(
            subprocess.check_output(
                ["git", "rev-parse", "--show-toplevel"], text=True
            ).strip()
        )
        runner = Runner(
            root,
            arguments.system,
            Processes(root),
            stage=arguments.stage,
            jobs=getattr(arguments, "jobs", 1),
        )
        metadata = runner.metadata()
        refresh_names = [
            name for name, operation in metadata.items() if operation["refresh"]
        ]
        if arguments.command in {"inputs", "combined"}:
            selected = (
                refresh_names if arguments.command == "inputs" else list(metadata)
            )
            scopes = ["flake.lock", "flake.nix"]
        elif arguments.command == "package" and metadata[arguments.name]["input"]:
            selected = [arguments.name, *refresh_names]
            scopes = []
        elif arguments.command == "package":
            selected = [arguments.name, *runner.dependent_refreshes(arguments.name)]
            scopes = []
        else:
            selected = [
                *(
                    arguments.names
                    or (refresh_names if arguments.refresh else list(metadata))
                ),
                *refresh_names,
            ]
            scopes = []
        scopes += [
            path
            for name in selected
            if name in metadata
            for path in metadata[name]["paths"]
        ]
        require_clean(root, sorted(set(scopes)))
        if arguments.command == "package":
            result = runner.package_transaction(arguments.name, arguments.arguments)
            if result.message:
                print(result.message)
            for notice in runner.outcomes:
                if notice.message:
                    print(f"{notice.name}: {notice.message}")
            return 1 if result.status else 0
        if arguments.command in {"inputs", "combined"}:
            lock = json.loads((root / "flake.lock").read_text())
            names = arguments.names if arguments.command == "inputs" else []
            runner.update_inputs(input_groups(lock, names))
        if arguments.command in {"packages", "combined"}:
            runner.packages(
                arguments.command == "packages" and arguments.refresh,
                arguments.maintain_lockfiles,
                arguments.names if arguments.command == "packages" else None,
            )
        sys.stdout.write(render(runner.outcomes))
        return int(any(result.status for result in runner.outcomes))
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        print(f"Update failed: {error}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
