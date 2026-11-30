import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import locked from "../repository-reader.lock.json" with { type: "json" };
import reader from "../vendor/repository-reader/package.json" with { type: "json" };
import { check, reword } from "./reword-command.mjs";

function git(directory, ...args) {
  return execFileSync("git", ["-C", directory, ...args], {
    encoding: "utf8",
  }).trimEnd();
}

function makeRepository(t) {
  const root = mkdtempSync(join(tmpdir(), "linked-worktree-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const main = join(root, "main");
  git(root, "init", "--quiet", "--initial-branch=main", main);
  git(main, "config", "user.name", "Fixture contributor");
  git(main, "config", "user.email", "fixture@example.invalid");
  git(main, "config", "commit.gpgSign", "false");
  writeFileSync(join(main, "main.txt"), "Main content\n");
  git(main, "add", "main.txt");
  git(main, "commit", "--quiet", "--message", "main subject");
  return { root, main };
}

function addLinkedCheckout(t) {
  const { root, main } = makeRepository(t);
  const linked = join(root, "linked");
  git(main, "worktree", "add", "--quiet", "-b", "linked", linked);
  writeFileSync(join(linked, "linked.txt"), "Linked content\n");
  git(linked, "add", "linked.txt");
  git(linked, "commit", "--quiet", "--message", "linked subject");
  return { main, linked };
}

test("the bundled repository reader matches the lock", () => {
  assert.deepEqual(locked, { name: reader.name, version: reader.version });
});

test("checks and rewords a commit in the main checkout", (t) => {
  const { main } = makeRepository(t);
  assert.strictEqual(check(main), "main subject");
  const result = reword(main, "edited main");
  assert.strictEqual(result.newHead, git(main, "rev-parse", "HEAD"));
  assert.strictEqual(check(main), "edited main");
});

test("checks the linked checkout's own HEAD", (t) => {
  const { linked } = addLinkedCheckout(t);
  assert.strictEqual(check(linked), "linked subject");
});
