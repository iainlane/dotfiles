# Prompt conformance

![A demo run][demo]

[demo]: docs/demo.webp

This suite measures how changes to the repository's assembled agent prompt
affect real repository work. The prompt under test is the one Nix builds for
this repository: the shared Claude rules, the installed output styles, and the
default output style from managed settings.

Each fixture gives Claude a short task, drawn from a historical failure, in an
isolated checkout of a pinned repository revision. The suite records what Claude
did, and Codex judges that evidence blindly against the fixture's criteria. An
improvement mode proposes prompt changes and measures them with the same
fixtures.

The candidate is the Claude model the managed settings select for daily use. The
configured Codex judge assesses its work, and the [shared OpenAI default] writes
improvement proposals. Nix pins the clients, the prompt inputs, and the fixture
tool environments so prompt variants can be compared with the same clients and
tools. Model responses can still vary between samples.

[shared OpenAI default]: ../../features/ai/models.nix

## Running the suite

Choose a result directory. It is the durable run store: repeating the same
command resumes the run and reuses completed fixture results.

```console
nix run .#claude-prompt-conformance -- ./prompt-results
```

On a terminal the suite presents a selection menu and live progress, then a
section for each completed test with Claude's response, its Git changelog,
changed files, and check results. Redirected output is JSON Lines; `--format`
selects either form explicitly.

Tests may be selected by name, category, or tag:

```console
nix run .#claude-prompt-conformance -- \
  ./prompt-results dotfiles-numeric-owner

nix run .#claude-prompt-conformance -- \
  ./prompt-results --category repository-change --tag typescript
```

`--list` prints the catalogue without making any model requests. `--demo` goes
further: it drives the whole display, from the selection menu to the finished
result sections, with scripted agents in place of real ones. A demo run reads no
credentials, opens no network connection, and makes no model requests, and its
evidence lives only in a temporary directory.

Ctrl-C stops a run gracefully, and evidence already written stays resumable. A
second Ctrl-C kills every agent process group and exits immediately.

`--jobs COUNT` bounds how many agent processes run at once (default six).
`--keep-workspaces` retains the checkouts alongside the evidence, and
`--unlink-first` removes a previous run store and starts again.

## Runtime configuration

The caller supplies the whole runtime configuration through command-line flags,
which name the manifests and directories a run loads. The package wrapper
supplies the suite's own half of that command line: the fixtures, runtime
helpers, tool environments, two pinned clients, and the efforts and limits used
to measure every prompt. The other half describes the prompt under test: the
candidate's context directory, the workspace overlay, the prompt manifest, the
managed settings file, the sources that a variant patches, and the candidate,
judge and improver models.

`nix run .#claude-prompt-conformance` supplies both halves, because the [`ai`
feature][ai-feature] builds the prompt this repository's own hosts deploy and
wraps the program with it. `nix build .#claude-prompt-conformance` builds the
program with the suite's flags alone, for a caller who assembles a prompt
configuration of their own. Either way, repeating a flag after the wrapper's own
replaces its value.

[ai-feature]: ../../features/ai/prompt-conformance.nix

## Prompt improvement

```console
nix run .#claude-prompt-conformance -- \
  ./prompt-results --all --improve
```

An improvement run races three competing prompt drafts and measures each over
five fresh samples per fixture. A draft must either gain at least three of those
samples on one criterion or clear every gate failure on the current prompt. In
both cases no criterion may lose two or more samples. Incomplete evidence also
rejects a draft, as does a gate failure when the current prompt had none. The
production prompt is never changed: a successful experiment writes
`tries/winner.patch`, which can be inspected and applied separately.
[docs/improvement.md] describes the tournament, the acceptance rule, and the
reserved regression checks.

[docs/improvement.md]: docs/improvement.md

## Fixtures

Each directory under `fixtures` contains `task.txt`, `case.json`, and one
response file for each calibration entry in the case: at least a vetted positive
and a negative one, and a partial response where the fixture calibrates a
partially correct reference. For local cases, `repository/base` contains the
starting files and `repository/known-good.patch` contains the reference change.
The build commits the base and applies the reference patch with Git. It reads
the commit message from `repository/known-good.commit`. Generate fixture patches
with `git diff --binary --unified=0`. The case uses `base` and `known-good` as
revisions and an empty URL for the generated repository. A `base.patch` supplies
the change for a review fixture, with `comparison` as the revision before the
patch. A partial reference uses `middling.patch` and `middling.commit`. Cases
with a historical checkout specify its URL and revisions directly.

`case.json` declares the repository, a short catalogue description, the task
kind, selection metadata, typed criteria, preparation commands, deterministic
commands, and calibration revisions. Write `@baseRevision@` in a verification
argument or a calibration entry that should use the base revision, and the
package resolves it to the declared revision. Review fixtures can declare a
comparison revision independently of the checked-out revision. A process
criterion sets `calibrate` to `false` when its evidence exists only during a
live agent run.

Fixture tasks contain the original problem evidence and a natural request to
investigate it. Solution constraints and output-style expectations belong to the
judge criteria, where they cannot coach the candidate.

## Further documentation

- [docs/evaluation.md]: the evidence captured by a run, judging and calibration,
  and the result store.
- [docs/improvement.md]: the prompt-improvement tournament.
- [docs/isolation.md]: sandboxing and credential handling.
- [docs/architecture.md]: code structure, checks, and the progress model.

[docs/evaluation.md]: docs/evaluation.md
[docs/isolation.md]: docs/isolation.md
[docs/architecture.md]: docs/architecture.md
