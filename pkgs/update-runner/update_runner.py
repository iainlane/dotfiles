import argparse
import html
import json
import os
import re
import shlex
import stat
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import IO, Protocol, TypedDict

HEADLINE_LENGTH = 200
SUCCESS_EXCERPT_LINES = 20
FAILURE_EXCERPT_LINES = 60
ERROR_CONTEXT_LINES = 5
LONGEST_EXCERPT_LINES = 200
LONGEST_LINE = 2000
SUMMARY_BUDGET = 512 * 1024
PULL_REQUEST_LIMIT = 40_000
EVALUATION_GATE = ["bash", "scripts/check-evaluation.bash"]


class Operation(TypedDict):
    refresh: bool
    paths: list[str]
    program: str
    input: str | None
    lockfileMaintenance: bool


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

    @property
    def explanation(self) -> str:
        return self.message or f"Exited with status {self.status}."


@dataclass(frozen=True)
class Step:
    args: tuple[str, ...]
    status: int
    stdout: str
    stderr: str


@dataclass(frozen=True)
class Attempt:
    outcome: Outcome
    steps: tuple[Step, ...] = ()

    def failed_step(self) -> Step | None:
        return next((step for step in reversed(self.steps) if step.status), None)


@dataclass(frozen=True)
class InputAttempt:
    outcome: Outcome
    updated_inputs: frozenset[str] = frozenset()


@dataclass(frozen=True)
class PackageUpdate:
    name: str
    args: list[str]
    providers: list[str]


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


NIX_ERROR = re.compile(r"^(\s*)error:(?:\s|$)")
STORE_PREFIX = re.compile(r"/nix/store/[a-z0-9]{32}-")
BUILD_FAILURE = re.compile(
    r"Cannot build '[^']*'\. Reason: builder failed with exit code \d+\."
)
FOLLOW_ON_FAILURE = re.compile(
    r"Reason: \d+ dependenc(?:y|ies) failed"
    r"|^Build failed due to failed dependency"
    r"|^build of '[^']*'(?:, '[^']*')* failed$"
)
PROBLEM = re.compile(r"fail|error", re.IGNORECASE)


def nix_errors(stderr: str) -> list[list[str]]:
    """Returns the lines of each `error:` block in Nix's standard error.

    A block starts at a line that begins with `error:` and continues over the
    indented lines after it, up to a blank line or the next `error:`. The lines
    have no indentation, and the first has no `error:` prefix.
    """
    lines = stderr.splitlines()
    blocks: list[list[str]] = []
    index = 0
    while index < len(lines):
        match = NIX_ERROR.match(lines[index])
        index += 1
        if not match:
            continue

        indent = len(match.group(1))
        block = [lines[index - 1].strip().removeprefix("error:").strip()]
        while index < len(lines) and lines[index].strip():
            continuation = len(lines[index]) - len(lines[index].lstrip())
            if NIX_ERROR.match(lines[index]) or continuation < max(indent, 1):
                break
            block.append(lines[index].strip())
            index += 1
        blocks.append(block)
    return blocks


def nix_error(stderr: str) -> str:
    """Returns the message of the last `error:` block in Nix's standard error.

    Nix follows a failed build with a block for each dependant that it could
    not build and, with `--keep-going`, a list of the failed builds. Those
    blocks give way to the last block before them. A failed build keeps only
    the derivation and the
    reason: the end of a build log is often a builder's advice or a remote
    builder's status line, so no single log line reliably states the cause.
    """
    blocks = nix_errors(stderr)
    block = next(
        (
            block
            for block in reversed(blocks)
            if not FOLLOW_ON_FAILURE.search(" ".join(block))
        ),
        blocks[-1] if blocks else [],
    )
    text = " ".join(block)
    build = BUILD_FAILURE.search(text)
    return build.group() if build else text


def headline(outcome: Outcome, attempt: Attempt | None) -> str:
    """Summarises a failure in one line.

    The text comes from the first of these that has any: the standard output of
    the command that failed, the last `error:` block of its standard error, the
    runner's own message, and the last line of its standard error that mentions
    an error or a failure, or else its last line.
    """
    step = attempt.failed_step() if attempt else None
    stdout, stderr = (step.stdout, step.stderr) if step else ("", "")
    lines = [line for line in stderr.splitlines() if line.strip()]
    problems = [line for line in lines if PROBLEM.search(line)]
    candidates = [
        stdout,
        nix_error(stderr),
        outcome.message,
        (problems or lines or [""])[-1],
    ]
    text = next(
        (collapsed for text in candidates if (collapsed := " ".join(text.split()))),
        f"Exited with status {outcome.status}.",
    )
    text = STORE_PREFIX.sub("", text)
    if len(text) <= HEADLINE_LENGTH:
        return text
    return text[: HEADLINE_LENGTH - 1].rstrip() + "…"


@dataclass(frozen=True)
class Failure:
    name: str
    headline: str


def failures(outcomes: list[Outcome], attempts: list[Attempt]) -> list[Failure]:
    return [
        Failure(
            outcome.name,
            headline(
                outcome,
                next(
                    (a for a in reversed(attempts) if a.outcome == outcome),
                    None,
                ),
            ),
        )
        for outcome in outcomes
        if outcome.status
    ]


REDACTIONS = (
    (re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}"), "[redacted]"),
    (re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}"), "[redacted]"),
    (re.compile(r"\bsk-[A-Za-z0-9_-]{20,}"), "[redacted]"),
    (
        re.compile(r"(\bbearer\s+)[A-Za-z0-9._~+/=-]{16,}", re.IGNORECASE),
        r"\1[redacted]",
    ),
    (re.compile(r"(://[^/\s:@]+:)[^/\s@]+@"), r"\1[redacted]@"),
)
NOISE = re.compile(r"^copying path '")


def redact(text: str) -> str:
    """Replaces the credentials in a text.

    Actions masks secrets in the job log only, not in a job summary, a pull
    request or an artefact, so every text for those goes through this.
    """
    for pattern, replacement in REDACTIONS:
        text = pattern.sub(replacement, text)
    return text


def fence(text: str) -> str:
    """Wraps text in a code fence that no backtick run inside can close."""
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    ticks = "`" * max(3, longest + 1)
    return f"{ticks}text\n{text}\n{ticks}"


def code_span(text: str) -> str:
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    ticks = "`" * (longest + 1)
    padding = " " if text.startswith("`") or text.endswith("`") else ""
    return f"{ticks}{padding}{text}{padding}{ticks}"


def label(outcome: Outcome) -> str:
    if outcome.status:
        return f"failed (exit status {outcome.status})"
    return "updated" if outcome.changed else "unchanged"


def excerpt(text: str, *, lines: int, error: bool) -> tuple[str, int]:
    """Returns the end of a stream and the number of lines that it left out.

    Lines about copying store paths are dropped. With `error`, the end of the
    stream includes the last `error:` block of Nix, up to a longer limit.
    """
    kept = [
        line if len(line) <= LONGEST_LINE else line[: LONGEST_LINE - 1] + "…"
        for line in redact(text).splitlines()
        if not NOISE.match(line)
    ]
    count = lines
    starts = [index for index, line in enumerate(kept) if line.startswith("error:")]
    if error and starts:
        block = len(kept) - starts[-1] + ERROR_CONTEXT_LINES
        count = min(max(lines, block), LONGEST_EXCERPT_LINES)
    omitted = max(0, len(kept) - count)
    return "\n".join(kept[omitted:]), omitted


def render_step(step: Step) -> list[str]:
    command = code_span(" ".join(step.args))
    lines = [f"{command} exited with status {step.status}.", ""]
    for name, text in (("stdout", step.stdout), ("stderr", step.stderr)):
        shown, omitted = excerpt(
            text,
            lines=FAILURE_EXCERPT_LINES if step.status else SUCCESS_EXCERPT_LINES,
            error=bool(step.status),
        )
        if not shown:
            continue
        count = len(shown.splitlines())
        heading = (
            f"{name} (the last {count} lines; {omitted} earlier lines left out)"
            if omitted
            else name
        )
        lines += [f"{heading}:", "", fence(shown), ""]
    return lines


def log_name(index: int, attempt: Attempt) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", attempt.outcome.name).strip("-")
    return f"{index:03d}-{slug[:60]}.log"


def render_attempt(index: int, attempt: Attempt) -> str:
    outcome = attempt.outcome
    lines = [
        "<details>",
        f"<summary>{html.escape(outcome.name)}: {label(outcome)}</summary>",
        "",
        f"Log file: {code_span(log_name(index, attempt))}",
        "",
    ]
    shown = [
        step for step in attempt.steps if step.status or step.stdout or step.stderr
    ]
    for step in shown:
        lines += render_step(step)
    if not attempt.steps:
        lines += ["It ran no commands.", ""]
    elif not shown:
        lines += ["It wrote no output.", ""]
    lines.append("</details>")
    return "\n".join(lines) + "\n"


def render_summary(
    outcomes: list[Outcome], attempts: list[Attempt], *, budget: int = SUMMARY_BUDGET
) -> str:
    """Renders the job summary: the report, then the output of each attempt.

    Failed attempts come first. The summary stops before the first attempt that
    would take it over `budget` bytes, and says how many it left out.
    """
    report = render(outcomes)
    if not attempts:
        return redact(report)

    ordered = sorted(
        enumerate(attempts, 1), key=lambda pair: not pair[1].outcome.status
    )
    text = f"{report}\n## Output\n"
    used = len(text.encode())
    shown = 0
    for index, attempt in ordered:
        block = "\n" + render_attempt(index, attempt)
        if used + len(block.encode()) > budget:
            break
        text += block
        used += len(block.encode())
        shown += 1
    omitted = len(ordered) - shown
    if omitted:
        text += (
            f"\n{omitted} more outputs were left out to keep the summary within "
            "its size limit. The complete logs have them.\n"
        )
    return redact(text)


@dataclass(frozen=True)
class UpdateReport:
    updated: tuple[str, ...]
    failures: tuple[Failure, ...]

    @classmethod
    def of(cls, outcomes: list[Outcome], attempts: list[Attempt]) -> "UpdateReport":
        updated = dict.fromkeys(
            outcome.name
            for outcome in outcomes
            if outcome.changed and not outcome.status
        )
        return cls(tuple(updated), tuple(failures(outcomes, attempts)))

    @classmethod
    def parse(cls, text: str) -> "UpdateReport":
        data = json.loads(text)
        return cls(
            tuple(data["updated"]),
            tuple(Failure(**failure) for failure in data["failures"]),
        )

    def to_json(self) -> str:
        return json.dumps(asdict(self), indent=2) + "\n"


def render_pull_request(
    report: UpdateReport,
    *,
    run_url: str,
    logs_url: str | None = None,
    limit: int = PULL_REQUEST_LIMIT,
) -> str:
    """Renders the updates and failures of a run for the pull request body.

    When the text would pass `limit` characters, it lists fewer updated names
    first and then fewer failures, and says how many it left out.
    """
    links = f"[Full update report]({run_url})"
    if logs_url:
        links += f" and [complete logs]({logs_url})"
    lines = [
        f"- {failure.name}: {code_span(failure.headline)}"
        for failure in report.failures
    ]

    def compose(updated: int, failed: int) -> str:
        sections: list[str] = []
        hidden = len(report.updated) - updated
        if report.updated:
            names = ", ".join(report.updated[:updated])
            if not updated:
                names = f"{hidden} items not listed"
            elif hidden:
                names += f" (and {hidden} more not listed)"
            sections.append(f"## Updated\n\n{names}")
        if report.failures:
            body = "\n".join(lines[:failed])
            hidden = len(lines) - failed
            if hidden:
                noun = "failure" if hidden == 1 else "failures"
                body += f"\n\n{hidden} more {noun} not listed."
            sections.append(f"## Failed or skipped updates\n\n{body.strip()}")
        if not sections:
            sections.append("No updates were needed.")
        return "\n\n".join([*sections, f"{links}."]) + "\n"

    for failed in range(len(lines), -1, -1):
        if len(compose(0, failed)) > limit:
            continue
        for updated in range(len(report.updated), -1, -1):
            text = compose(updated, failed)
            if len(text) <= limit:
                return redact(text)
    return redact(compose(0, 0))


def render_log(attempt: Attempt) -> str:
    outcome = attempt.outcome
    lines = [f"{outcome.name}: {label(outcome)}", ""]
    if outcome.message:
        lines += [outcome.message, ""]
    for step in attempt.steps:
        lines += [
            f"$ {shlex.join(step.args)}",
            f"exit status: {step.status}",
            "",
            "--- stdout ---",
            *step.stdout.splitlines(),
            "--- stderr ---",
            *step.stderr.splitlines(),
        ]
    return redact("\n".join(lines)) + "\n"


def write_output(
    directory: Path, outcomes: list[Outcome], attempts: list[Attempt]
) -> None:
    logs = directory / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    for index, attempt in enumerate(attempts, 1):
        (logs / log_name(index, attempt)).write_text(render_log(attempt))
    (directory / "summary.md").write_text(render_summary(outcomes, attempts))
    report = UpdateReport.of(outcomes, attempts)
    (directory / "report.json").write_text(report.to_json())


def render(outcomes: list[Outcome]) -> str:
    sections = [
        (
            "Updated",
            [result for result in outcomes if result.status == 0 and result.changed],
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
            if result.status:
                lines += [
                    f"  > {line}" for line in result.explanation.strip().splitlines()
                ]
    return "\n".join(lines) + "\n" if lines else "No updates were needed.\n"


class Executor(Protocol):
    def run(self, args: list[str]) -> subprocess.CompletedProcess[str]: ...


def tee(source: IO[str], sink: IO[str]) -> str:
    lines: list[str] = []
    for line in source:
        lines.append(line)
        sink.write(line)
        sink.flush()
    return "".join(lines)


class Processes:
    """Runs commands, capturing both streams.

    The standard error also goes to the job log as the command writes it.
    """

    def __init__(self, root: Path) -> None:
        self.root = root

    def run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        print("+ " + " ".join(args), file=sys.stderr)
        with subprocess.Popen(
            args,
            cwd=self.root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        ) as process:
            if process.stdout is None or process.stderr is None:
                raise ValueError(f"Could not capture the output of {args[0]}.")

            with ThreadPoolExecutor(max_workers=1) as pool:
                stderr = pool.submit(tee, process.stderr, sys.stderr)
                stdout = process.stdout.read()
                status = process.wait()
                return subprocess.CompletedProcess(
                    args, status, stdout, stderr.result()
                )


class Runner:
    def __init__(
        self, root: Path, system: str, executor: Executor, *, stage: bool
    ) -> None:
        self.root = root
        self.system = system
        self.executor = executor
        self.stage = stage
        self.outcomes: list[Outcome] = []
        self.attempts: list[Attempt] = []
        self.steps: list[Step] = []
        self._metadata: dict[str, Operation] | None = None
        self._plan: MaintenancePlan | None = None

    def run(
        self, args: list[str], *, data: bool = False
    ) -> subprocess.CompletedProcess[str]:
        """Runs a command and records what it wrote.

        The standard output of a command with `data` is a result for the
        runner, such as JSON, and is not recorded unless the command fails.
        """
        result = self.executor.run(args)
        stdout = "" if data and not result.returncode else result.stdout or ""
        self.steps.append(
            Step(tuple(args), result.returncode, stdout, result.stderr or "")
        )
        return result

    def record(self, outcome: Outcome, start: int) -> Outcome:
        """Keeps an outcome with the commands that were run since `start`."""
        self.attempts.append(Attempt(outcome, tuple(self.steps[start:])))
        return outcome

    def metadata(self) -> dict[str, Operation]:
        if self._metadata is not None:
            return self._metadata
        result = self.run(
            [
                "nix",
                "eval",
                "--json",
                f".#legacyPackages.{self.system}.updaterMetadata",
            ],
            data=True,
        )
        if result.returncode:
            raise ValueError("Could not evaluate updater metadata.")
        metadata: dict[str, Operation] = json.loads(result.stdout)
        self._metadata = metadata
        return metadata

    def plan(self) -> MaintenancePlan:
        if self._plan is not None:
            return self._plan
        result = self.run(["nix", "run", ".#update-plan", "--", "describe"], data=True)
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
        return self.run(EVALUATION_GATE).returncode == 0

    def execute(self, name: str, args: list[str]) -> Outcome:
        metadata = self.metadata()
        operation = metadata[name]
        if "--refresh" in args and not operation["refresh"]:
            return Outcome(name, 1, "This updater does not support --refresh.")
        result = self.run(
            [
                "nix",
                "build",
                "--no-link",
                "--print-out-paths",
                f".#legacyPackages.{self.system}.updaterScripts.{name}",
            ],
            data=True,
        )
        if result.returncode:
            return Outcome(
                name, result.returncode, "Could not build the updater executable."
            )
        paths = result.stdout.strip().splitlines()
        if len(paths) != 1:
            return Outcome(name, 1, "Expected one updater executable output.")
        result = self.run([str(Path(paths[0]) / "bin" / operation["program"]), *args])
        if not result.returncode:
            return Outcome(name)
        return Outcome(name, result.returncode, result.stdout.strip())

    def accept(self, snapshot: Snapshot, changed: list[str]) -> None:
        snapshot.include_new_files()
        snapshot.discard_removed_new_files()
        if self.stage and changed:
            git(self.root, "add", "--", *changed)

    def dependent_refreshes(self, name: str) -> list[str]:
        plan = self.plan()
        return [
            other
            for other in plan["refreshOrder"]
            if name in plan["dependencies"][other]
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
        self.outcomes.extend(updated or [result])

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
        start = len(self.steps)
        attempt = self._relock(inputs, updater, args, finalize=finalize)
        self.record(attempt.outcome, start)
        return attempt

    def _relock(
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
                else self.run(["nix", "flake", "update", *inputs])
            )
            status = result.status if isinstance(result, Outcome) else result.returncode
            message = (
                result.message if isinstance(result, Outcome) else result.stdout.strip()
            )
            if status:
                raise ValueError(message or "The input could not be relocked.")
            changed_files = self.include_changes(snapshot)
            if not changed_files:
                return InputAttempt(Outcome(name))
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
                raise ValueError(f"{failed.name}: {failed.explanation}")
            if finalize and not self.evaluate():
                raise ValueError(
                    "The candidate input update failed the no-build evaluation gate."
                )
            updated_inputs = frozenset(before.changes(after, follow_aliases=False))
            changed = snapshot.changed_files()
            if finalize:
                self.accept(snapshot, changed)
            return InputAttempt(Outcome(name, changed=bool(changed)), updated_inputs)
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
        start = len(self.steps)
        outcome = self._update_package(name, args, finalize=finalize)
        return self.record(outcome, start)

    def _update_package(self, name: str, args: list[str], *, finalize: bool) -> Outcome:
        metadata = self.metadata()
        operation = metadata[name]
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
                refreshed = self.refresh(dependents)
                failed = next(
                    (refresh for refresh in refreshed if refresh.status), None
                )
                if failed:
                    raise ValueError(f"{failed.name}: {failed.explanation}")
                if finalize and not self.evaluate():
                    raise ValueError(
                        "The candidate package update failed the no-build evaluation gate."
                    )
            changed = snapshot.changed_files()
            if finalize:
                self.accept(snapshot, changed)
            return Outcome(name, changed=bool(changed))
        except (ValueError, OSError, subprocess.CalledProcessError) as error:
            self.restore(snapshot)
            return Outcome(name, 1, str(error))

    def _run_packages(
        self, updates: list[PackageUpdate], failed: set[str], *, finalize: bool
    ) -> None:
        for update in updates:
            skipped = failed.intersection(update.providers)
            if skipped:
                result = Outcome(
                    update.name,
                    1,
                    "Skipped because a required provider failed: "
                    + ", ".join(sorted(skipped))
                    + ".",
                )
            else:
                result = self.package_transaction(
                    update.name, update.args, finalize=finalize
                )
            if result.status:
                failed.add(update.name)
            self.outcomes.append(result)

    def _attempt_packages(
        self, updates: list[PackageUpdate], failed: set[str]
    ) -> str | None:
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
        attempt_start = len(self.attempts)
        step_start = len(self.steps)
        batch_failed = failed.copy()
        accepted = False
        discarded: Attempt | None = None
        try:
            self._run_packages(updates, batch_failed, finalize=False)
            changed = snapshot.changed_files()
            if changed and not self.evaluate():
                raise ValueError(
                    "The package batch failed the no-build evaluation gate."
                )
            self.accept(snapshot, changed)
            accepted = True
        except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
            gate = tuple(
                step
                for step in self.steps[step_start:]
                if list(step.args) == EVALUATION_GATE
            )
            names = ", ".join(update.name for update in updates)
            discarded = Attempt(Outcome(names, 1, str(error)), gate)
            return str(error)
        finally:
            if not accepted:
                self.restore(snapshot)
                del self.outcomes[outcome_start:]
                del self.attempts[attempt_start:]
                if discarded:
                    self.attempts.append(discarded)
        failed.update(batch_failed)
        return None

    def _update_packages(self, updates: list[PackageUpdate], failed: set[str]) -> None:
        if len(updates) <= 1:
            self._run_packages(updates, failed, finalize=True)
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

    def packages(self, refresh: bool, maintain_lockfiles: bool = False) -> None:
        plan = self.plan()
        metadata = self.metadata()
        updates = []
        for name in plan["refreshOrder" if refresh else "order"]:
            if refresh:
                args = ["--refresh"]
            elif maintain_lockfiles and metadata[name]["lockfileMaintenance"]:
                args = ["--maintain-lockfile"]
            else:
                args = []
            updates.append(PackageUpdate(name, args, plan["dependencies"][name]))
        self._update_packages(updates, set())


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--system", required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    pull_request = commands.add_parser("pull-request")
    pull_request.add_argument("--report", type=Path, required=True)
    pull_request.add_argument("--run-url", required=True)
    pull_request.add_argument("--logs-url")
    for command in ["package", "packages", "inputs", "combined"]:
        subparser = commands.add_parser(command)
        subparser.add_argument("--stage", action="store_true")
        subparser.add_argument("--output", type=Path)
        if command == "package":
            subparser.add_argument("name")
            subparser.add_argument("arguments", nargs=argparse.REMAINDER)
        if command in {"packages", "combined"}:
            modes = subparser.add_mutually_exclusive_group()
            if command == "packages":
                modes.add_argument("--refresh", action="store_true")
            modes.add_argument("--maintain-lockfiles", action="store_true")
        if command == "inputs":
            subparser.add_argument("names", nargs="*")
    arguments = parser.parse_args()
    if arguments.command == "pull-request":
        report = UpdateReport.parse(arguments.report.read_text())
        sys.stdout.write(
            render_pull_request(
                report, run_url=arguments.run_url, logs_url=arguments.logs_url
            )
        )
        return 0

    runner: Runner | None = None
    try:
        root = Path(
            subprocess.check_output(
                ["git", "rev-parse", "--show-toplevel"], text=True
            ).strip()
        )
        runner = Runner(root, arguments.system, Processes(root), stage=arguments.stage)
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
            selected = refresh_names if arguments.refresh else list(metadata)
            scopes = []
        scopes += [path for name in selected for path in metadata[name]["paths"]]
        require_clean(root, sorted(set(scopes)))
        if arguments.command == "package":
            result = runner.package_transaction(arguments.name, arguments.arguments)
            if result.message:
                print(result.message)
            outcomes = [result]
        else:
            if arguments.command in {"inputs", "combined"}:
                lock = json.loads((root / "flake.lock").read_text())
                names = arguments.names if arguments.command == "inputs" else []
                runner.update_inputs(input_groups(lock, names))
            if arguments.command in {"packages", "combined"}:
                runner.packages(
                    arguments.command == "packages" and arguments.refresh,
                    arguments.maintain_lockfiles,
                )
            outcomes = runner.outcomes
            sys.stdout.write(render(outcomes))
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        print(f"Update failed: {error}")
        outcomes = [
            *(runner.outcomes if runner else []),
            Outcome("update-runner", 1, str(error)),
        ]
    if arguments.output and runner:
        write_output(arguments.output, outcomes, runner.attempts)
    return int(any(result.status for result in outcomes))


if __name__ == "__main__":
    sys.exit(main())
