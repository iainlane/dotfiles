import json
import os
import subprocess
import tempfile
import threading
import time
import unittest
from collections.abc import Callable, Collection
from concurrent.futures import ALL_COMPLETED, Future, wait
from contextlib import chdir, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from update_runner import (
    Attempt,
    DirtyPathsError,
    Failure,
    LockGraph,
    Outcome,
    Runner,
    Snapshot,
    Step,
    failures,
    headline,
    input_groups,
    main,
    render,
    require_clean,
    tee,
)


class SnapshotTest(unittest.TestCase):
    def test_restores_only_owned_files_and_preserves_the_index(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(
                ["git", "-C", str(root), "config", "user.name", "Test"], check=True
            )
            subprocess.run(
                [
                    "git",
                    "-C",
                    str(root),
                    "config",
                    "user.email",
                    "test@example.invalid",
                ],
                check=True,
            )
            package = root / "pkgs/fixture"
            package.mkdir(parents=True)
            original = package / "source.json"
            original.write_text("original\n")
            original.chmod(0o755)
            (package / "link").symlink_to("source.json")
            (root / "unrelated").write_text("before\n")
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            subprocess.run(
                ["git", "-C", str(root), "commit", "-qm", "initial"], check=True
            )
            (root / "unrelated").write_text("staged\n")
            subprocess.run(["git", "-C", str(root), "add", "unrelated"], check=True)
            (root / "librechat-password").write_text("unrelated private file\n")
            (package / "existing-private.txt").write_text("untouched")
            require_clean(root, ["pkgs/fixture"])
            snapshot = Snapshot(root, ["pkgs/fixture"])
            original.unlink()
            (package / "link").unlink()
            (package / "new.json").write_text("partial\n")
            snapshot.include_new_files()
            indexed = subprocess.check_output(
                ["git", "-C", str(root), "ls-files"], text=True
            )
            snapshot.restore()
            self.assertEqual(
                {
                    "indexed": indexed,
                    "private": (package / "existing-private.txt").read_text(),
                    "source": original.read_text(),
                    "mode": original.stat().st_mode & 0o777,
                    "link": os.readlink(package / "link"),
                    "new": (package / "new.json").exists(),
                    "unrelated": (root / "unrelated").read_text(),
                    "password": (root / "librechat-password").read_text(),
                    "staged": subprocess.check_output(
                        ["git", "-C", str(root), "diff", "--cached", "--name-only"],
                        text=True,
                    ),
                },
                {
                    "indexed": "pkgs/fixture/link\npkgs/fixture/new.json\npkgs/fixture/source.json\nunrelated\n",
                    "private": "untouched",
                    "source": "original\n",
                    "mode": 0o755,
                    "link": "source.json",
                    "new": False,
                    "unrelated": "staged\n",
                    "password": "unrelated private file\n",
                    "staged": "unrelated\n",
                },
            )

    def test_refuses_dirty_owned_files(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)

            def git(*args: str) -> None:
                subprocess.run(["git", "-C", str(root), *args], check=True)

            git("init", "-q")
            git("config", "user.name", "Test")
            git("config", "user.email", "test@example.invalid")
            (root / "modified").write_text("committed\n")
            (root / "unrelated").write_text("committed\n")
            git("add", ".")
            git("commit", "-qm", "initial")
            (root / "modified").write_text("unstaged\n")
            (root / "unrelated").write_text("unstaged\n")
            (root / "added").write_text("staged\n")
            git("add", "added")
            with self.assertRaises(DirtyPathsError) as raised:
                require_clean(root, ["added", "modified"])
            self.assertEqual(
                (type(raised.exception), raised.exception.paths),
                (DirtyPathsError, ["added", "modified"]),
            )


SYSTEM = "fixture"
STORE = Path("/nix/store")

# A fake updater takes its command-line arguments and returns its exit status,
# its standard output and optionally its standard error.
Updater = Callable[[list[str]], tuple[int, str] | tuple[int, str, str]]


class FakeEvaluator:
    """Evaluates the fixture repository and records each evaluation.

    The tree fails to evaluate when flake.lock or any package's `source` file
    contains "invalid". A list of packages fails when one of their `source`
    files contains "invalid".
    """

    def __init__(self, root: Path) -> None:
        self.root = root
        self.trees = 0
        self.package_lists: list[list[str]] = []

    def tree(self) -> subprocess.CompletedProcess[str]:
        self.trees += 1
        lock = json.loads((self.root / "flake.lock").read_text())
        sources = [path.read_text() for path in self.root.glob("pkgs/*/source")]
        revisions = [
            node.get("locked", {}).get("rev") for node in lock["nodes"].values()
        ]
        invalid = "invalid" in [*revisions, *sources]
        return subprocess.CompletedProcess(["evaluate", "tree"], int(invalid), "", "")

    def packages(self, names: list[str]) -> subprocess.CompletedProcess[str]:
        self.package_lists.append(names)
        sources = [self.root / f"pkgs/{name}/source" for name in names]
        invalid = any(
            path.exists() and path.read_text() == "invalid" for path in sources
        )
        return subprocess.CompletedProcess(["evaluate", *names], int(invalid), "", "")


class FakeNix:
    """Runs the commands that `Runner` issues against a fixture repository.

    The metadata lists each updater with its package directory, and `nix build`
    returns a store path for each updater. Running the program in that path
    calls the updater. `nix flake update` sets each named input in flake.lock to
    its entry in `releases`, or to "new". Every package is available on the
    fixture system except those in `unavailable`. `plan_error` returns the
    standard error of a failing `update-plan`, or None when the plan succeeds.
    `evaluator` is the evaluator for a runner that uses these commands.
    """

    def __init__(
        self,
        root: Path,
        plan: dict,
        updaters: dict[str, Updater],
        *,
        maintained: tuple[str, ...] = (),
        unavailable: tuple[str, ...] = (),
        releases: dict[str, str] | None = None,
        plan_error: Callable[[], str | None] = lambda: None,
    ) -> None:
        self.root = root
        self.plan = plan
        self.updaters = updaters
        self.releases = releases or {}
        self.evaluator = FakeEvaluator(root)
        self.plan_error = plan_error
        self.commands: list[list[str]] = []
        self.metadata = {
            name: {
                "refresh": True,
                "paths": [f"pkgs/{name}"],
                "program": name,
                "input": None,
                "lockfileMaintenance": name in maintained,
                "available": name not in unavailable,
            }
            for name in updaters
        }

    def run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        self.commands.append(args)
        scripts = f".#legacyPackages.{SYSTEM}.updaterScripts."
        match args:
            case ["nix", "eval", "--json", installable] if (
                installable == f".#legacyPackages.{SYSTEM}.updaterMetadata"
            ):
                return subprocess.CompletedProcess(args, 0, json.dumps(self.metadata))
            case ["nix", "run", ".#update-plan", "--", "describe"]:
                if error := self.plan_error():
                    return subprocess.CompletedProcess(args, 1, "", error)
                return subprocess.CompletedProcess(args, 0, json.dumps(self.plan))
            case ["nix", "build", "--no-link", "--print-out-paths", installable] if (
                installable.removeprefix(scripts) in self.updaters
            ):
                name = installable.removeprefix(scripts)
                return subprocess.CompletedProcess(args, 0, f"{STORE / name}\n")
            case ["nix", "flake", "update", *inputs]:
                lock = json.loads((self.root / "flake.lock").read_text())
                roots = lock["nodes"][lock["root"]]["inputs"]
                for name in inputs:
                    node = roots.setdefault(name, name)
                    lock["nodes"].setdefault(node, {})["locked"] = {
                        "rev": self.releases.get(name, "new")
                    }
                (self.root / "flake.lock").write_text(json.dumps(lock))
                return subprocess.CompletedProcess(args, 0, "")
            case [program, *arguments] if updater := self.updater(program):
                status, output, *error = updater(arguments)
                return subprocess.CompletedProcess(args, status, output, *error)
        return subprocess.CompletedProcess(args, 127, "")

    def updater(self, program: str) -> Updater | None:
        path = Path(program)
        name = path.parent.parent.name
        if path.parent.parent.parent != STORE or path.parent.name != "bin":
            return None
        if name not in self.updaters or self.metadata[name]["program"] != path.name:
            return None
        return self.updaters[name]


class TransactionTest(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(
            ["git", "-C", str(self.root), "config", "core.excludesFile", "/dev/null"],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(self.root), "config", "user.name", "Test"], check=True
        )
        subprocess.run(
            [
                "git",
                "-C",
                str(self.root),
                "config",
                "user.email",
                "test@example.invalid",
            ],
            check=True,
        )
        for name in ["caddy", "pi", "independent"]:
            directory = self.root / "pkgs" / name
            directory.mkdir(parents=True)
            (directory / "source").write_text("old")
        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "version": 7,
                    "root": "root",
                    "nodes": {
                        "root": {
                            "inputs": {"nixpkgs": "nixpkgs", "llm-agents": "llm-agents"}
                        },
                        "nixpkgs": {"locked": {"rev": "old"}},
                        "llm-agents": {"locked": {"rev": "old"}},
                    },
                }
            )
        )
        (self.root / "flake.nix").write_text("unchanged")
        subprocess.run(["git", "-C", str(self.root), "add", "."], check=True)
        subprocess.run(
            ["git", "-C", str(self.root), "commit", "-qm", "initial"], check=True
        )
        (self.root / "librechat-password").write_text("unrelated")

    def runner(self, nix: FakeNix, *, stage: bool = False, jobs: int = 1) -> Runner:
        return Runner(
            self.root, SYSTEM, nix, stage=stage, jobs=jobs, evaluator=nix.evaluator
        )

    def lock(self) -> dict[str, str]:
        lock = json.loads((self.root / "flake.lock").read_text())
        nodes = lock["nodes"]
        return {
            name: nodes[node]["locked"]["rev"]
            for name, node in nodes[lock["root"]]["inputs"].items()
        }

    def source(self, name: str) -> str:
        return (self.root / f"pkgs/{name}/source").read_text()

    def write(self, name: str, source: str) -> None:
        (self.root / f"pkgs/{name}/source").write_text(source)

    def staged(self) -> list[str]:
        return subprocess.check_output(
            ["git", "-C", str(self.root), "diff", "--cached", "--name-only"],
            text=True,
        ).splitlines()

    def test_combined_run_stages_flake_refresh_before_package_maintenance(self) -> None:
        def update(args: list[str]) -> tuple[int, str]:
            self.assertEqual(self.lock(), {"nixpkgs": "new", "llm-agents": "new"})
            if args == ["--refresh"]:
                self.assertEqual(self.source("pi"), "old")
                self.write("pi", "refreshed")
            else:
                self.assertEqual(args, ["--maintain-lockfile"])
                self.assertEqual(self.source("pi"), "refreshed")
                self.assertEqual(
                    subprocess.check_output(
                        ["git", "show", ":pkgs/pi/source"], text=True
                    ),
                    "refreshed",
                )
                self.write("pi", "maintained")
            return 0, "Done in 1s"

        nix = FakeNix(
            self.root,
            {"order": ["pi"], "refreshOrder": ["pi"], "dependencies": {"pi": []}},
            {"pi": update},
            maintained=("pi",),
        )
        arguments = [
            "update-runner",
            "--system",
            SYSTEM,
            "combined",
            "--stage",
            "--maintain-lockfiles",
        ]
        with (
            chdir(self.root),
            patch("sys.argv", arguments),
            patch("update_runner.Processes", return_value=nix),
            patch("update_runner.NixEvaluator", return_value=nix.evaluator),
            redirect_stdout(StringIO()) as report,
        ):
            self.assertEqual(main(), 0)
            self.assertEqual(
                subprocess.check_output(["git", "show", ":pkgs/pi/source"], text=True),
                "maintained",
            )
            self.assertEqual(
                subprocess.check_output(
                    ["git", "diff", "--cached", "--name-only"], text=True
                ).splitlines(),
                ["flake.lock", "pkgs/pi/source"],
            )
        self.assertEqual(
            report.getvalue(), "## Updated\n\n- llm-agents\n- nixpkgs\n- pi\n"
        )

    def test_successful_batch_relocks_refreshes_and_validates_once(self) -> None:
        def refresh(args: list[str]) -> tuple[int, str]:
            revisions = self.lock()
            self.write("caddy", f"{revisions['nixpkgs']}/{revisions['llm-agents']}")
            return 0, "Done in 1s"

        nix = FakeNix(self.root, {"refreshOrder": ["caddy"]}, {"caddy": refresh})
        runner = self.runner(nix)
        runner.update_inputs([["nixpkgs"], ["llm-agents"]])
        self.assertEqual(
            (
                [
                    args
                    for args in nix.commands
                    if args[:3] == ["nix", "flake", "update"]
                ],
                [args for args in nix.commands if args[-1] == "--refresh"],
                nix.evaluator.trees,
                runner.outcomes,
                self.source("caddy"),
            ),
            (
                [["nix", "flake", "update", "nixpkgs", "llm-agents"]],
                [[str(STORE / "caddy/bin/caddy"), "--refresh"]],
                1,
                [Outcome("nixpkgs", changed=True), Outcome("llm-agents", changed=True)],
                "new/new",
            ),
        )

    def test_failed_batch_restores_partial_files_and_preserves_coupled_groups(
        self,
    ) -> None:
        partial = self.root / "pkgs/caddy/partial"

        def refresh(args: list[str]) -> tuple[int, str]:
            revisions = self.lock()
            self.write("caddy", f"{revisions['nixpkgs']}/{revisions['llm-agents']}")
            if "nixpkgs-measured-boot" in revisions:
                partial.write_text("partial")
            return 0, ""

        nix = FakeNix(
            self.root,
            {"refreshOrder": ["caddy"]},
            {"caddy": refresh},
            releases={"nixpkgs-measured-boot": "invalid"},
        )
        runner = self.runner(nix, stage=True)
        coupled = ["lanzaboote", "nixpkgs-measured-boot"]
        runner.update_inputs([["llm-agents"], coupled, ["nixpkgs"]])
        staged = subprocess.check_output(
            ["git", "-C", str(self.root), "diff", "--cached", "--name-only"], text=True
        )
        self.assertEqual(
            (
                [
                    args[3:]
                    for args in nix.commands
                    if args[:3] == ["nix", "flake", "update"]
                ],
                runner.outcomes,
                self.lock(),
                self.source("caddy"),
                partial.exists(),
                staged.splitlines(),
            ),
            (
                [
                    ["llm-agents", *coupled, "nixpkgs"],
                    ["llm-agents"],
                    [*coupled, "nixpkgs"],
                    coupled,
                    ["nixpkgs"],
                ],
                [
                    Outcome("llm-agents", changed=True),
                    Outcome(
                        "lanzaboote, nixpkgs-measured-boot",
                        1,
                        "The candidate input update failed the no-build evaluation gate.",
                    ),
                    Outcome("nixpkgs", changed=True),
                ],
                {"nixpkgs": "new", "llm-agents": "new"},
                "new/new",
                False,
                ["flake.lock", "pkgs/caddy/source"],
            ),
        )

    def test_unchanged_batch_does_not_plan_refreshes_or_evaluate_targets(self) -> None:
        nix = FakeNix(
            self.root, {}, {}, releases={"nixpkgs": "old", "llm-agents": "old"}
        )
        runner = self.runner(nix)
        runner.update_inputs([["nixpkgs"], ["llm-agents"]])
        self.assertEqual(
            (nix.commands, render(runner.outcomes)),
            (
                [
                    [
                        "nix",
                        "eval",
                        "--json",
                        f".#legacyPackages.{SYSTEM}.updaterMetadata",
                    ],
                    ["nix", "flake", "update", "nixpkgs", "llm-agents"],
                ],
                "No updates were needed.\n",
            ),
        )

    def test_failed_input_restores_its_refreshes_and_keeps_independent_success(
        self,
    ) -> None:
        def refresh(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                if args != ["--refresh"]:
                    return 1, "Unsupported updater arguments."
                lock = self.lock()
                self.write(name, lock["llm-agents"])
                if lock["nixpkgs"] == "new":
                    (self.root / f"pkgs/{name}/partial").write_text("partial")
                    return 1, f"Cannot refresh {name}."
                return 0, ""

            return run

        runner = self.runner(
            FakeNix(
                self.root,
                {"refreshOrder": ["caddy", "pi"]},
                {name: refresh(name) for name in ["caddy", "pi"]},
            )
        )
        failed = runner.input_transaction(["nixpkgs"])
        accepted = runner.input_transaction(["llm-agents"])
        self.assertEqual(
            {
                "failed": failed,
                "accepted": accepted,
                "lock": self.lock(),
                "caddy": self.source("caddy"),
                "pi": self.source("pi"),
                "partial": (self.root / "pkgs/caddy/partial").exists(),
                "unrelated": (self.root / "librechat-password").read_text(),
            },
            {
                "failed": Outcome("nixpkgs", 1, "caddy: Cannot refresh caddy."),
                "accepted": Outcome("llm-agents", changed=True),
                "lock": {"nixpkgs": "old", "llm-agents": "new"},
                "caddy": "new",
                "pi": "new",
                "partial": False,
                "unrelated": "unrelated",
            },
        )

    def test_a_failure_reports_the_attempt_that_isolated_the_input(self) -> None:
        plans: list[None] = []

        def plan_error() -> str | None:
            plans.append(None)
            if self.lock()["llm-agents"] != "new":
                return None
            return f"error: cannot plan on call {len(plans)}\n"

        runner = self.runner(
            FakeNix(self.root, {"refreshOrder": []}, {}, plan_error=plan_error)
        )
        runner.update_inputs([["nixpkgs"], ["llm-agents"]])
        self.assertEqual(
            (runner.outcomes, failures(runner.outcomes, runner.attempts)),
            (
                [
                    Outcome("nixpkgs", changed=True),
                    Outcome("llm-agents", 1, "Could not determine maintenance order."),
                ],
                [Failure("llm-agents", "cannot plan on call 3")],
            ),
        )

    def test_refreshes_only_affected_packages_in_provider_order(self) -> None:
        calls: list[tuple[str, list[str]]] = []

        def refresh(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                calls.append((name, args))
                self.write(name, "refreshed")
                return 0, ""

            return run

        names = ["independent", "caddy", "pi"]
        runner = self.runner(
            FakeNix(
                self.root,
                {
                    "refreshOrder": names,
                    "dependencies": {
                        "independent": [],
                        "caddy": ["provider"],
                        "pi": ["caddy", "provider"],
                    },
                    "inputDependencies": {
                        "independent": ["nixpkgs"],
                        "provider": ["llm-agents"],
                        "caddy": [],
                        "pi": [],
                    },
                },
                {name: refresh(name) for name in names},
            )
        )
        result = runner.input_transaction(["llm-agents"])
        self.assertEqual(
            (result, calls, {name: self.source(name) for name in names}),
            (
                Outcome("llm-agents", changed=True),
                [("caddy", ["--refresh"]), ("pi", ["--refresh"])],
                {"independent": "old", "caddy": "refreshed", "pi": "refreshed"},
            ),
        )

    def test_a_later_input_failure_preserves_an_earlier_accepted_lock(self) -> None:
        def caddy(args: list[str]) -> tuple[int, str]:
            if self.lock()["nixpkgs"] == "new":
                return 1, "Hash discovery failed."
            return 0, ""

        runner = self.runner(
            FakeNix(
                self.root,
                {
                    "refreshOrder": ["caddy", "pi"],
                    "dependencies": {"caddy": [], "pi": []},
                    "inputDependencies": {"caddy": ["nixpkgs"], "pi": ["llm-agents"]},
                },
                {"caddy": caddy, "pi": lambda args: (0, "")},
            )
        )
        accepted = runner.input_transaction(["llm-agents"])
        failed = runner.input_transaction(["nixpkgs"])
        self.assertEqual(
            (accepted, failed, self.lock()),
            (
                Outcome("llm-agents", changed=True),
                Outcome("nixpkgs", 1, "caddy: Hash discovery failed."),
                {"nixpkgs": "old", "llm-agents": "new"},
            ),
        )

    def test_a_failed_coupled_update_restores_both_inputs(self) -> None:
        original = (self.root / "flake.lock").read_bytes()
        runner = self.runner(
            FakeNix(
                self.root,
                {
                    "refreshOrder": ["caddy", "pi"],
                    "dependencies": {"caddy": [], "pi": []},
                    "inputDependencies": {"caddy": ["nixpkgs"], "pi": ["llm-agents"]},
                },
                {
                    name: lambda args: (1, "An unaffected updater ran.")
                    for name in ["caddy", "pi"]
                },
                releases={"lanzaboote": "new", "nixpkgs-measured-boot": "invalid"},
            )
        )
        failed = runner.input_transaction(["lanzaboote", "nixpkgs-measured-boot"])
        self.assertEqual(
            (failed, (self.root / "flake.lock").read_bytes()),
            (
                Outcome(
                    "lanzaboote, nixpkgs-measured-boot",
                    1,
                    "The candidate input update failed the no-build evaluation gate.",
                ),
                original,
            ),
        )

    def test_a_failed_consumer_refresh_restores_its_provider_update(self) -> None:
        def caddy(args: list[str]) -> tuple[int, str]:
            self.write("caddy", "new")
            return 0, ""

        def pi(args: list[str]) -> tuple[int, str]:
            self.write("pi", "new")
            return 1, "Consumer refresh failed."

        runner = self.runner(
            FakeNix(
                self.root,
                {
                    "refreshOrder": ["caddy", "pi"],
                    "dependencies": {"caddy": [], "pi": ["caddy"]},
                },
                {"caddy": caddy, "pi": pi},
            )
        )
        result = runner.package_transaction("caddy", [])
        self.assertEqual(
            {
                "result": result,
                "sources": [self.source(name) for name in ["caddy", "pi"]],
                "outcomes": runner.outcomes,
            },
            {
                "result": Outcome("caddy", 1, "pi: Consumer refresh failed."),
                "sources": ["old", "old"],
                "outcomes": [],
            },
        )

    def test_failed_candidate_evaluation_rolls_back_a_package_update(self) -> None:
        # The package check rejects an available package before its dependents
        # refresh. The full gate checks a package that is unavailable on the
        # runner's system.
        cases = [
            ((), "The candidate package update failed to evaluate.", [], 0),
            (
                ("caddy",),
                "The candidate package update failed the no-build evaluation gate.",
                [["--refresh"]],
                1,
            ),
        ]
        for unavailable, message, refreshes, gates in cases:
            with self.subTest(unavailable=unavailable):
                self.check_failed_evaluation(unavailable, message, refreshes, gates)

    def check_failed_evaluation(
        self,
        unavailable: tuple[str, ...],
        message: str,
        refreshes: list[list[str]],
        gates: int,
    ) -> None:
        refreshed: list[list[str]] = []

        def caddy(args: list[str]) -> tuple[int, str]:
            self.write("caddy", "invalid")
            return 0, ""

        def pi(args: list[str]) -> tuple[int, str]:
            refreshed.append(args)
            return 0, ""

        nix = FakeNix(
            self.root,
            {
                "refreshOrder": ["caddy", "pi"],
                "dependencies": {"caddy": [], "pi": ["caddy"]},
            },
            {"caddy": caddy, "pi": pi},
            unavailable=unavailable,
        )
        result = self.runner(nix).package_transaction("caddy", [])
        self.assertEqual(
            {
                "result": result,
                "source": self.source("caddy"),
                "refreshes": refreshed,
                "gates": nix.evaluator.trees,
            },
            {
                "result": Outcome("caddy", 1, message),
                "source": "old",
                "refreshes": refreshes,
                "gates": gates,
            },
        )

    def test_failed_provider_skips_dependents_but_not_independent_updates(self) -> None:
        def update(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                self.write(name, "updated")
                return 0, ""

            return run

        names = ["caddy", "pi", "independent"]
        runner = self.runner(
            FakeNix(
                self.root,
                {
                    "order": names,
                    "refreshOrder": names,
                    "dependencies": {"caddy": [], "pi": ["caddy"], "independent": []},
                },
                {
                    "caddy": lambda args: (1, "Failed."),
                    "pi": update("pi"),
                    "independent": update("independent"),
                },
            )
        )
        runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "sources": {name: self.source(name) for name in names},
            },
            {
                "outcomes": [
                    Outcome("caddy", 1, "Failed."),
                    Outcome(
                        "pi", 1, "Skipped because a required provider failed: caddy."
                    ),
                    Outcome("independent", changed=True),
                ],
                "sources": {"caddy": "old", "pi": "old", "independent": "updated"},
            },
        )

    def test_lockfile_maintenance_reaches_only_the_updaters_that_support_it(
        self,
    ) -> None:
        def update(name: str, supported: list[list[str]]) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                if args and args not in supported:
                    return 1, "Unsupported updater arguments."
                self.write(name, "maintained" if args else "updated")
                return 0, ""

            return run

        nix = FakeNix(
            self.root,
            {
                "order": ["caddy", "pi"],
                "refreshOrder": ["caddy", "pi"],
                "dependencies": {"caddy": [], "pi": []},
            },
            {
                "caddy": update("caddy", []),
                "pi": update("pi", [["--maintain-lockfile"]]),
            },
            maintained=("pi",),
        )
        runner = self.runner(nix)
        runner.packages(False, maintain_lockfiles=True)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "sources": {name: self.source(name) for name in ["caddy", "pi"]},
                "evaluations": nix.evaluator.trees,
            },
            {
                "outcomes": [
                    Outcome("caddy", changed=True),
                    Outcome("pi", changed=True),
                ],
                "sources": {"caddy": "updated", "pi": "maintained"},
                "evaluations": 1,
            },
        )

    def test_batch_stages_package_and_input_changes_after_evaluation(self) -> None:
        gate_index = []
        new_file = self.root / "pkgs/caddy/generated"
        replaced_file = self.root / "pkgs/caddy/replaced"
        staged = self.staged

        def update_caddy(args: list[str]) -> tuple[int, str]:
            if args == ["--refresh"]:
                replaced_file.unlink()
            else:
                new_file.write_text("generated")
                replaced_file.write_text("replaced")
            return 0, ""

        def update_input(args: list[str]) -> tuple[int, str]:
            result = nix.run(["nix", "flake", "update", "nixpkgs"])
            nix.plan["inputDependencies"]["caddy"] = ["nixpkgs"]
            nix.metadata["caddy"]["program"] = "refresh-caddy"
            return result.returncode, ""

        class InspectingEvaluator(FakeEvaluator):
            def tree(self) -> subprocess.CompletedProcess[str]:
                git_tracked = subprocess.check_output(
                    ["git", "-C", str(self.root), "ls-files", "pkgs/caddy/generated"],
                    text=True,
                ).splitlines()
                gate_index.append((staged(), git_tracked))
                return super().tree()

        nix = FakeNix(
            self.root,
            {
                "order": ["caddy", "nixpkgs"],
                "refreshOrder": ["caddy"],
                "dependencies": {"caddy": [], "nixpkgs": []},
                "inputDependencies": {"caddy": []},
            },
            {"caddy": update_caddy, "nixpkgs": update_input},
        )
        nix.evaluator = InspectingEvaluator(self.root)
        nix.metadata["nixpkgs"].update(
            input="nixpkgs", paths=["flake.nix", "flake.lock"], refresh=False
        )
        runner = self.runner(nix, stage=True)
        runner.packages(False)
        self.assertEqual(
            (
                runner.outcomes,
                gate_index,
                subprocess.check_output(
                    [
                        "git",
                        "-C",
                        str(self.root),
                        "status",
                        "--porcelain",
                        "--",
                        "pkgs/caddy",
                        "flake.lock",
                    ],
                    text=True,
                ).splitlines(),
            ),
            (
                [Outcome("caddy", changed=True), Outcome("nixpkgs", changed=True)],
                [([], ["pkgs/caddy/generated"])],
                ["M  flake.lock", "A  pkgs/caddy/generated"],
            ),
        )

    def test_failed_batch_replays_after_rolling_back_new_files(self) -> None:
        bad_file = self.root / "pkgs/caddy/generated"
        accepted_file = self.root / "pkgs/independent/generated"
        (self.root / "unrelated").write_text("already staged")
        subprocess.run(["git", "-C", str(self.root), "add", "unrelated"], check=True)
        observed = []
        source = self.source

        class StateAwareNix(FakeNix):
            def run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
                self.metadata["independent"]["program"] = (
                    f"independent-{source('caddy')}"
                )
                return super().run(args)

        def caddy(args: list[str]) -> tuple[int, str]:
            observed.append(("caddy", accepted_file.exists()))
            self.write("caddy", "invalid")
            bad_file.write_text("generated")
            return 0, ""

        def pi(args: list[str]) -> tuple[int, str]:
            observed.append(("pi", self.source("caddy")))
            self.write("pi", "updated")
            return 0, "Done in 1s"

        def independent(args: list[str]) -> tuple[int, str]:
            observed.append(("independent", self.source("caddy")))
            accepted_file.write_text("generated")
            return 0, ""

        names = ["independent", "caddy", "pi"]
        nix = StateAwareNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {"caddy": [], "pi": ["caddy"], "independent": []},
            },
            {"caddy": caddy, "pi": pi, "independent": independent},
        )
        runner = self.runner(nix, stage=True)
        runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "staged": self.staged(),
                "newFile": bad_file.exists(),
                "sources": [self.source(name) for name in ["caddy", "pi"]],
                "observed": observed,
            },
            {
                "outcomes": [
                    Outcome("independent", changed=True),
                    Outcome(
                        "caddy", 1, "The candidate package update failed to evaluate."
                    ),
                    Outcome(
                        "pi", 1, "Skipped because a required provider failed: caddy."
                    ),
                ],
                "staged": ["pkgs/independent/generated", "unrelated"],
                "newFile": False,
                "sources": ["old", "old"],
                "observed": [
                    ("independent", "old"),
                    ("caddy", True),
                    ("pi", "invalid"),
                    ("independent", "old"),
                    ("caddy", True),
                    ("pi", "invalid"),
                    ("caddy", True),
                ],
            },
        )

    def test_unchanged_package_batch_reuses_metadata_and_plan(self) -> None:
        names = ["caddy", "pi"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {name: lambda args: (0, "") for name in names},
        )
        runner = self.runner(nix)
        runner.packages(False)
        self.assertEqual(
            (
                runner.outcomes,
                [
                    command
                    for command in nix.commands
                    if command[:2] in (["nix", "run"], ["nix", "eval"])
                ],
                (nix.evaluator.trees, nix.evaluator.package_lists),
            ),
            (
                [Outcome("caddy"), Outcome("pi")],
                [
                    ["nix", "run", ".#update-plan", "--", "describe"],
                    [
                        "nix",
                        "eval",
                        "--json",
                        f".#legacyPackages.{SYSTEM}.updaterMetadata",
                    ],
                ],
                (0, []),
            ),
        )

    def test_parallel_updates_wait_only_for_overlapping_paths(self) -> None:
        for overlapping, peak in [(False, 2), (True, 1)]:
            with self.subTest(overlapping=overlapping):
                for name in ["caddy", "independent"]:
                    self.write(name, "old")
                self.check_parallel_updates(overlapping, peak)

    def check_parallel_updates(self, overlapping: bool, running: int) -> None:
        # The stage waits for a running update only after it has started every
        # update that it may start. Each updater is held until that first wait,
        # so the number of updates passed to it is what the stage ran together.
        running_at_first_wait: list[int] = []
        stage_waiting = threading.Event()
        held: list[bool] = []

        def waiting(
            futures: Collection[Future[Outcome]],
            timeout: float | None = None,
            return_when: str = ALL_COMPLETED,
        ):
            if not running_at_first_wait:
                running_at_first_wait.append(len(futures))
            stage_waiting.set()
            return wait(futures, timeout, return_when)

        def update(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                held.append(stage_waiting.wait(timeout=30))
                self.write(name, "updated")
                return 0, ""

            return run

        names = ["caddy", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {name: update(name) for name in names},
        )
        if overlapping:
            nix.metadata["independent"]["paths"] = ["pkgs/independent", "pkgs/caddy"]
        runner = self.runner(nix, jobs=2)
        with patch("update_runner.wait", waiting):
            runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "runningAtFirstWait": running_at_first_wait[0],
                "held": all(held),
            },
            {
                "outcomes": [
                    Outcome("caddy", changed=True),
                    Outcome("independent", changed=True),
                ],
                "runningAtFirstWait": running,
                "held": True,
            },
        )

    def test_batch_refreshes_each_dependent_once_after_its_providers(self) -> None:
        calls = []

        def provider(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                time.sleep(0.2)
                self.write(name, "updated")
                return 0, ""

            return run

        def pi(args: list[str]) -> tuple[int, str]:
            calls.append((args, self.source("caddy"), self.source("independent")))
            if args == ["--refresh"]:
                self.write("pi", "refreshed")
            return 0, ""

        names = ["caddy", "independent", "pi"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {
                    "caddy": [],
                    "independent": [],
                    "pi": ["caddy", "independent"],
                },
            },
            {
                "caddy": provider("caddy"),
                "independent": provider("independent"),
                "pi": pi,
            },
        )
        runner = self.runner(nix, jobs=3)
        runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "calls": calls,
                "source": self.source("pi"),
                "packageEvaluations": nix.evaluator.package_lists,
                "treeEvaluations": nix.evaluator.trees,
            },
            {
                "outcomes": [
                    Outcome("caddy", changed=True),
                    Outcome("independent", changed=True),
                    Outcome("pi"),
                ],
                "calls": [
                    ([], "updated", "updated"),
                    (["--refresh"], "updated", "updated"),
                ],
                "source": "refreshed",
                "packageEvaluations": [["caddy", "independent", "pi"]],
                "treeEvaluations": 1,
            },
        )

    def test_named_packages_limit_the_run_to_those_updaters(self) -> None:
        def update(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                self.write(name, "updated")
                return 0, ""

            return run

        names = ["caddy", "pi", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {name: update(name) for name in names},
        )
        arguments = [
            "update-runner",
            "--system",
            SYSTEM,
            "packages",
            "--jobs",
            "2",
            "independent",
            "caddy",
        ]
        with (
            chdir(self.root),
            patch("sys.argv", arguments),
            patch("update_runner.Processes", return_value=nix),
            patch("update_runner.NixEvaluator", return_value=nix.evaluator),
            redirect_stdout(StringIO()) as report,
        ):
            status = main()
        self.assertEqual(
            {
                "status": status,
                "report": report.getvalue(),
                "sources": {name: self.source(name) for name in names},
            },
            {
                "status": 0,
                "report": "## Updated\n\n- caddy\n- independent\n",
                "sources": {"caddy": "updated", "pi": "old", "independent": "updated"},
            },
        )

    def test_an_unknown_package_name_fails_before_any_update(self) -> None:
        nix = FakeNix(
            self.root,
            {"order": ["caddy"], "refreshOrder": ["caddy"], "dependencies": {}},
            {"caddy": lambda args: (0, "")},
        )
        arguments = ["update-runner", "--system", SYSTEM, "packages", "missing"]
        with (
            chdir(self.root),
            patch("sys.argv", arguments),
            patch("update_runner.Processes", return_value=nix),
            patch("update_runner.NixEvaluator", return_value=nix.evaluator),
            redirect_stdout(StringIO()) as report,
        ):
            status = main()
        self.assertEqual(
            {
                "status": status,
                "report": report.getvalue(),
                "updaterRuns": [
                    command
                    for command in nix.commands
                    if command[0].startswith(f"{STORE}/")
                ],
            },
            {
                "status": 1,
                "report": "Update failed: Unknown updaters: missing\n",
                "updaterRuns": [],
            },
        )

    def test_an_update_that_fails_alongside_others_runs_again_alone(self) -> None:
        cases = [
            (False, Outcome("caddy", changed=True)),
            (True, Outcome("caddy", 1, "Failed.")),
        ]
        for persistent, outcome in cases:
            with self.subTest(persistent=persistent):
                for name in ["caddy", "independent"]:
                    self.write(name, "old")
                self.check_solo_retry(persistent, outcome)

    def check_solo_retry(self, persistent: bool, outcome: Outcome) -> None:
        independent_started = threading.Event()
        independent_running = threading.Event()
        caddy_checked = threading.Event()
        attempts = []

        def caddy(args: list[str]) -> tuple[int, str]:
            independent_started.wait(timeout=30)
            alongside = independent_running.is_set()
            attempts.append(alongside)
            caddy_checked.set()
            if alongside or persistent:
                return 1, "Failed."
            self.write("caddy", "updated")
            return 0, ""

        def independent(args: list[str]) -> tuple[int, str]:
            independent_running.set()
            independent_started.set()
            caddy_checked.wait(timeout=30)
            self.write("independent", "updated")
            independent_running.clear()
            return 0, ""

        names = ["caddy", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {"caddy": caddy, "independent": independent},
        )
        runner = self.runner(nix, jobs=2)
        runner.packages(False)
        self.assertEqual(
            {"outcomes": runner.outcomes, "attempts": attempts},
            {
                "outcomes": [outcome, Outcome("independent", changed=True)],
                "attempts": [True, False],
            },
        )

    def test_a_failed_dependent_refresh_rolls_back_its_provider(self) -> None:
        def caddy(args: list[str]) -> tuple[int, str]:
            self.write("caddy", "refreshed")
            return 0, ""

        names = ["caddy", "pi"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {"caddy": [], "pi": ["caddy"]},
            },
            {"caddy": caddy, "pi": lambda args: (1, "Failed.")},
        )
        runner = self.runner(nix)
        runner.packages(True)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "sources": {name: self.source(name) for name in names},
            },
            {
                "outcomes": [
                    Outcome("caddy", 1, "pi: Failed."),
                    Outcome(
                        "pi", 1, "Skipped because a required provider failed: caddy."
                    ),
                ],
                "sources": {"caddy": "old", "pi": "old"},
            },
        )

    def test_the_stage_reloads_metadata_only_while_no_update_runs(self) -> None:
        independent_running = threading.Event()
        pi_started = threading.Event()
        reloads_while_running = []
        handshakes: list[bool] = []

        class WatchingNix(FakeNix):
            def run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
                if args[:2] == ["nix", "eval"]:
                    reloads_while_running.append(independent_running.is_set())
                return super().run(args)

        # caddy finishes only after independent has started, and independent
        # keeps running until pi starts. The stage therefore schedules pi after
        # caddy's change while independent runs.
        def caddy(args: list[str]) -> tuple[int, str]:
            handshakes.append(independent_running.wait(timeout=30))
            self.write("caddy", "updated")
            return 0, ""

        def independent(args: list[str]) -> tuple[int, str]:
            independent_running.set()
            handshakes.append(pi_started.wait(timeout=30))
            self.write("independent", "updated")
            independent_running.clear()
            return 0, ""

        def pi(args: list[str]) -> tuple[int, str]:
            pi_started.set()
            self.write("pi", "updated")
            return 0, ""

        names = ["caddy", "independent", "pi"]
        nix = WatchingNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {"caddy": caddy, "independent": independent, "pi": pi},
        )
        runner = self.runner(nix, jobs=2)
        runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "reloadedWhileRunning": any(reloads_while_running),
                "handshakes": handshakes,
            },
            {
                "outcomes": [Outcome(name, changed=True) for name in names],
                "reloadedWhileRunning": False,
                "handshakes": [True, True],
            },
        )

    def test_a_refresh_that_succeeds_on_retry_reports_success(self) -> None:
        pi_attempts = []

        def refresh(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                self.write(name, "refreshed")
                return 0, ""

            return run

        def pi(args: list[str]) -> tuple[int, str]:
            pi_attempts.append(args)
            if len(pi_attempts) == 1:
                return 1, "Failed once."
            self.write("pi", "refreshed")
            return 0, ""

        names = ["caddy", "pi", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {
                    "caddy": [],
                    "pi": ["caddy"],
                    "independent": ["caddy", "pi"],
                },
            },
            {
                "caddy": refresh("caddy"),
                "pi": pi,
                "independent": refresh("independent"),
            },
        )
        runner = self.runner(nix)
        runner.packages(True)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "sources": {name: self.source(name) for name in names},
            },
            {
                "outcomes": [Outcome(name, changed=True) for name in names],
                "sources": {name: "refreshed" for name in names},
            },
        )

    def test_a_coupled_input_update_in_a_batch_reports_its_group(self) -> None:
        coupled = ["lanzaboote", "nixpkgs-measured-boot"]
        lock = json.loads((self.root / "flake.lock").read_text())
        for name in coupled:
            lock["nodes"]["root"]["inputs"][name] = name
            lock["nodes"][name] = {"locked": {"rev": "old"}}
        (self.root / "flake.lock").write_text(json.dumps(lock))

        def lanzaboote(args: list[str]) -> tuple[int, str]:
            return nix.run(["nix", "flake", "update", *coupled]).returncode, ""

        def independent(args: list[str]) -> tuple[int, str]:
            self.write("independent", "updated")
            return 0, ""

        nix = FakeNix(
            self.root,
            {
                "order": ["lanzaboote", "independent"],
                "refreshOrder": [],
                "dependencies": {"lanzaboote": [], "independent": []},
                "inputDependencies": {},
            },
            {"lanzaboote": lanzaboote, "independent": independent},
        )
        nix.metadata["lanzaboote"].update(
            input="lanzaboote", paths=["flake.nix", "flake.lock"], refresh=False
        )
        runner = self.runner(nix, jobs=2)
        runner.packages(False)
        # A batch that had to split would evaluate the tree once for each half.
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "treeEvaluations": nix.evaluator.trees,
                "lock": self.lock(),
            },
            {
                "outcomes": [
                    Outcome("lanzaboote, nixpkgs-measured-boot", changed=True),
                    Outcome("independent", changed=True),
                ],
                "treeEvaluations": 1,
                "lock": {
                    "nixpkgs": "old",
                    "llm-agents": "old",
                    "lanzaboote": "new",
                    "nixpkgs-measured-boot": "new",
                },
            },
        )

    def test_an_updater_that_cannot_start_fails_without_splitting_the_batch(
        self,
    ) -> None:
        independent_runs = []

        def caddy(args: list[str]) -> tuple[int, str]:
            raise FileNotFoundError(2, "No such file or directory", "update-caddy")

        def independent(args: list[str]) -> tuple[int, str]:
            independent_runs.append(args)
            self.write("independent", "updated")
            return 0, ""

        names = ["caddy", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {"caddy": caddy, "independent": independent},
        )
        runner = self.runner(nix)
        runner.packages(False)
        self.assertEqual(
            {"outcomes": runner.outcomes, "independentRuns": independent_runs},
            {
                "outcomes": [
                    Outcome(
                        "caddy",
                        1,
                        "Could not run the updater: [Errno 2] No such file or "
                        "directory: 'update-caddy'",
                    ),
                    Outcome("independent", changed=True),
                ],
                "independentRuns": [[]],
            },
        )

    def test_an_update_that_removes_its_updater_is_restored(self) -> None:
        def caddy(args: list[str]) -> tuple[int, str]:
            self.write("caddy", "updated")
            del nix.metadata["caddy"]
            return 0, ""

        nix = FakeNix(
            self.root,
            {"refreshOrder": ["caddy"], "dependencies": {"caddy": []}},
            {"caddy": caddy},
        )
        result = self.runner(nix).package_transaction("caddy", [])
        self.assertEqual(
            (result, self.source("caddy")),
            (
                Outcome("caddy", 1, "The updater metadata no longer lists: caddy"),
                "old",
            ),
        )

    def test_a_rejected_batch_keeps_the_commands_that_rejected_it(self) -> None:
        def caddy(args: list[str]) -> tuple[int, str]:
            self.write("caddy", "refreshed")
            return 0, ""

        names = ["caddy", "pi"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {"caddy": [], "pi": ["caddy"]},
            },
            {"caddy": caddy, "pi": lambda args: (1, "Failed.")},
        )
        runner = self.runner(nix)
        runner.packages(True)
        build = Step(
            (
                "nix",
                "build",
                "--no-link",
                "--print-out-paths",
                f".#legacyPackages.{SYSTEM}.updaterScripts.pi",
            ),
            0,
            "",
            "",
        )
        refresh = Step((str(STORE / "pi/bin/pi"), "--refresh"), 1, "Failed.", "")
        self.assertEqual(
            next(
                attempt
                for attempt in runner.attempts
                if attempt.outcome.name == "caddy, pi"
            ),
            Attempt(
                Outcome("caddy, pi", 1, "pi: Failed."),
                (
                    build,
                    refresh,
                    Step(("evaluate", "caddy", "pi"), 0, "", ""),
                    build,
                    refresh,
                ),
            ),
        )

    def test_a_rejected_batch_keeps_a_failed_command_outside_its_attempts(
        self,
    ) -> None:
        failures_left = [1]

        def plan_error() -> str | None:
            if self.source("caddy") != "updated" or not failures_left:
                return None
            failures_left.pop()
            return "error: plan failed\n"

        def update(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                self.write(name, "updated")
                return 0, ""

            return run

        names = ["caddy", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {name: update(name) for name in names},
            plan_error=plan_error,
        )
        runner = self.runner(nix)
        runner.packages(False)
        self.assertEqual(
            next(
                attempt
                for attempt in runner.attempts
                if attempt.outcome.name == "caddy, independent"
            ),
            Attempt(
                Outcome(
                    "caddy, independent", 1, "Could not determine maintenance order."
                ),
                (
                    Step(
                        ("nix", "run", ".#update-plan", "--", "describe"),
                        1,
                        "",
                        "error: plan failed\n",
                    ),
                ),
            ),
        )

    def test_an_accepted_batch_records_its_evaluations(self) -> None:
        def update(name: str) -> Updater:
            def run(args: list[str]) -> tuple[int, str]:
                self.write(name, "updated")
                return 0, ""

            return run

        names = ["caddy", "independent"]
        nix = FakeNix(
            self.root,
            {
                "order": names,
                "refreshOrder": names,
                "dependencies": {name: [] for name in names},
            },
            {name: update(name) for name in names},
        )
        runner = self.runner(nix)
        runner.packages(False)
        self.assertEqual(
            [attempt for attempt in runner.attempts if attempt.evaluation],
            [
                Attempt(
                    Outcome("evaluation of caddy, independent"),
                    (
                        Step(("evaluate", "caddy", "independent"), 0, "", ""),
                        Step(("evaluate", "tree"), 0, "", ""),
                    ),
                    True,
                )
            ],
        )

    def test_an_input_update_refreshes_its_dependents_only_once(self) -> None:
        refreshes = []

        def caddy(args: list[str]) -> tuple[int, str]:
            refreshes.append(args)
            self.write("caddy", self.lock()["nixpkgs"])
            return 0, ""

        def nixpkgs(args: list[str]) -> tuple[int, str]:
            return nix.run(["nix", "flake", "update", "nixpkgs"]).returncode, ""

        def independent(args: list[str]) -> tuple[int, str]:
            self.write("independent", "updated")
            return 0, ""

        nix = FakeNix(
            self.root,
            {
                "order": ["nixpkgs", "independent"],
                "refreshOrder": ["caddy"],
                "dependencies": {
                    "caddy": ["nixpkgs"],
                    "nixpkgs": [],
                    "independent": [],
                },
                "inputDependencies": {"caddy": ["nixpkgs"]},
            },
            {"caddy": caddy, "nixpkgs": nixpkgs, "independent": independent},
        )
        nix.metadata["nixpkgs"].update(
            input="nixpkgs", paths=["flake.nix", "flake.lock"], refresh=False
        )
        runner = self.runner(nix, jobs=2)
        runner.packages(False)
        self.assertEqual(
            {
                "outcomes": runner.outcomes,
                "refreshes": refreshes,
                "source": self.source("caddy"),
            },
            {
                "outcomes": [
                    Outcome("nixpkgs", changed=True),
                    Outcome("independent", changed=True),
                ],
                "refreshes": [["--refresh"]],
                "source": "new",
            },
        )


class HeadlineTest(unittest.TestCase):
    def test_summarises_a_failure_in_one_line(self) -> None:
        store = "/nix/store/" + "a" * 32
        cases = {
            "an evaluation error": (
                Outcome("llm-agents", 1, "Could not determine maintenance order."),
                Step(
                    ("nix", "run", ".#update-plan"),
                    1,
                    "",
                    "evaluating derivation 'path:/x#update-plan'\n"
                    "error:\n"
                    "       … while evaluating the attribute 'optionalValue.value'\n"
                    "       (stack trace truncated; use '--show-trace' to show the full, detailed trace)\n"
                    "\n"
                    "       error: llm-agents now provides AgentsView 0.51.0. Review\n"
                    "       iainlane/agentsview's consolidated/v0.50.0-fixes branch before updating\n"
                    "       pkgs/agentsview to a different release.\n",
                ),
                "llm-agents now provides AgentsView 0.51.0. Review iainlane/agentsview's consolidated/v0.50.0-fixes branch before updating pkgs/agentsview to a different release.",
            ),
            "a fixed-output hash mismatch": (
                Outcome("pi", 1, "The updater executable could not be built."),
                Step(
                    ("nix", "build"),
                    1,
                    "",
                    f"error: hash mismatch in fixed-output derivation '{store}-source.drv':\n"
                    "         specified: sha256-AAAA=\n"
                    "            got:    sha256-BBBB=\n",
                ),
                "hash mismatch in fixed-output derivation 'source.drv': specified: sha256-AAAA= got: sha256-BBBB=",
            ),
            "a failed build with log lines": (
                Outcome("agentsview", 1, "failed"),
                Step(
                    ("nix", "build"),
                    1,
                    "",
                    f"error: Cannot build '{store}-agentsview.drv'.\n"
                    "       Reason: builder failed with exit code 1.\n"
                    f"       Output paths:\n         {store}-agentsview\n"
                    "       Last 4 log lines:\n"
                    "       > npm error code ENOTCACHED\n"
                    "       > ERROR: npm failed to install dependencies\n"
                    "       > 2. If the error being thrown is something similar to ...\n"
                    "       > [nixbuild.net] Build 1 finished with status 'build_failed'.\n"
                    "       For full logs, run:\n"
                    f"         nix log {store}-agentsview.drv\n",
                ),
                "Cannot build 'agentsview.drv'. Reason: builder failed with exit code 1.",
            ),
            "a hash mismatch followed by failed dependants": (
                Outcome("trmnl-liquid-cli", 1),
                Step(
                    ("nix", "build"),
                    1,
                    "",
                    f"error: hash mismatch in fixed-output derivation '{store}-nokogiri.gem.drv':\n"
                    "         specified: sha256-AAAA=\n"
                    "            got:    sha256-BBBB=\n"
                    f"error: Cannot build '{store}-ruby-nokogiri.drv'.\n"
                    "       Reason: 1 dependency failed.\n"
                    "error: Build failed due to failed dependency\n"
                    f"error: Cannot build '{store}-ruby-loofah.drv'.\n"
                    "       Reason: 2 dependencies failed.\n"
                    "error: Build failed due to failed dependency\n"
                    f"error: build of '{store}-check.drv^out', '{store}-system.drv^out' failed\n",
                ),
                "hash mismatch in fixed-output derivation 'nokogiri.gem.drv': specified: sha256-AAAA= got: sha256-BBBB=",
            ),
            "a rejected patch hunk followed by applied ones": (
                Outcome("pi-pretty", 1),
                Step(
                    ("update-pi-pretty",),
                    1,
                    "",
                    "patching file src/tools/read.ts\n"
                    "Hunk #1 FAILED at 85.\n"
                    "1 out of 2 hunks FAILED -- saving rejects to file src/tools/read.ts.rej\n"
                    "patching file src/types.ts\n"
                    "Hunk #1 succeeded at 66 (offset 2 lines).\n",
                ),
                "1 out of 2 hunks FAILED -- saving rejects to file src/tools/read.ts.rej",
            ),
            "a script that explains its failure": (
                Outcome("caddy", 1, "Caddy update failed: no release."),
                Step(
                    ("caddy",),
                    1,
                    "Caddy update failed: no release.\n",
                    "error: unrelated\n",
                ),
                "Caddy update failed: no release.",
            ),
            "only plain standard error": (
                Outcome("caddy", 1),
                Step(("caddy",), 1, "", "fetching\nconnection reset by peer\n\n"),
                "connection reset by peer",
            ),
        }
        for name, (outcome, step, expected) in cases.items():
            with self.subTest(name):
                self.assertEqual(headline(outcome, Attempt(outcome, (step,))), expected)

    def test_uses_the_runner_message_and_shortens_a_long_headline(self) -> None:
        skipped = Outcome("pi", 1, "Skipped because a required provider failed: caddy.")
        long = Outcome("pi", 1, "word " * 100)
        self.assertEqual(
            (
                headline(skipped, None),
                headline(long, None),
                headline(Outcome("x", 3), None),
            ),
            (
                "Skipped because a required provider failed: caddy.",
                "word " * 39 + "word…",
                "Exited with status 3.",
            ),
        )


class TeeTest(unittest.TestCase):
    def test_copies_a_stream_to_a_sink_and_returns_it(self) -> None:
        sink = StringIO()
        self.assertEqual(
            (tee(StringIO("one\ntwo"), sink), sink.getvalue()),
            ("one\ntwo", "one\ntwo"),
        )


class LockGraphTest(unittest.TestCase):
    def test_compares_reachable_inputs_without_using_node_labels(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "flake.lock"

            def graph(revision: str, suffix: str) -> LockGraph:
                path.write_text(
                    json.dumps(
                        {
                            "version": 7,
                            "root": f"root{suffix}",
                            "nodes": {
                                f"root{suffix}": {
                                    "inputs": {
                                        "tools": f"tools{suffix}",
                                        "compiler": ["tools", "compiler"],
                                        "consumer": f"consumer{suffix}",
                                        "independent": f"independent{suffix}",
                                    }
                                },
                                f"tools{suffix}": {
                                    "inputs": {"compiler": f"compiler{suffix}"}
                                },
                                f"consumer{suffix}": {
                                    "inputs": {"compiler": ["compiler"]}
                                },
                                f"compiler{suffix}": {"locked": {"rev": revision}},
                                f"independent{suffix}": {"locked": {"rev": "same"}},
                            },
                        }
                    )
                )
                return LockGraph.read(path)

            before = graph("old", "")
            relabelled = graph("old", "_2")
            changed = graph("new", "_2")
            self.assertEqual(
                (
                    before.changes(relabelled),
                    before.changes(changed),
                    before.changes(changed, follow_aliases=False),
                ),
                (set(), {"compiler", "consumer", "tools"}, {"tools"}),
            )


class ReportTest(unittest.TestCase):
    def test_lists_updates_and_failure_messages(self) -> None:
        self.assertEqual(
            render(
                [
                    Outcome("independent", changed=True),
                    Outcome("unchanged"),
                    Outcome("nixpkgs", status=1, message="Caddy could not refresh."),
                    Outcome(
                        "dependent", status=1, message="Skipped after provider failed."
                    ),
                ]
            ),
            "## Updated\n\n- independent\n\n## Failed or skipped updates\n\n- nixpkgs\n  > Caddy could not refresh.\n- dependent\n  > Skipped after provider failed.\n",
        )

    def test_expands_coupled_inputs_and_follows_aliases(self) -> None:
        lock = {
            "nodes": {
                "root": {
                    "inputs": {
                        "lanzaboote": "l",
                        "nixpkgs-measured-boot": "n",
                        "hermes-agent": "h",
                        "uv2nix": ["hermes-agent", "uv2nix"],
                    }
                }
            }
        }
        self.assertEqual(
            input_groups(lock, ["uv2nix", "lanzaboote", "nixpkgs-measured-boot"]),
            [["hermes-agent"], ["lanzaboote", "nixpkgs-measured-boot"]],
        )


if __name__ == "__main__":
    unittest.main()
