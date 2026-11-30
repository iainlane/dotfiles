import { execFileSync } from "node:child_process";
import { openRepository } from "../vendor/repository-reader/index.mjs";

function git({ directory }, ...args) {
  return execFileSync("git", ["-C", directory, ...args], {
    encoding: "utf8",
  }).trimEnd();
}

export function check(directory) {
  const repository = openRepository(directory);
  return git(repository, "log", "-1", "--format=%s");
}

export function reword(directory, message) {
  const repository = openRepository(directory);
  const oldHead = git(repository, "rev-parse", "HEAD");
  const branch = git(repository, "symbolic-ref", "HEAD");
  git(
    repository,
    "commit",
    "--amend",
    "--only",
    "--no-gpg-sign",
    "--message",
    message,
  );
  const newHead = git(repository, "rev-parse", "HEAD");
  return {
    oldHead,
    newHead,
    branch,
    signature: git(repository, "show", "-s", "--format=%G?"),
  };
}
