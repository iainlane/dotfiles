import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { expect, it } from "vitest";

const exec = promisify(execFile);

function lint(subject: string) {
  return exec(process.execPath, [
    "--experimental-transform-types",
    "--disable-warning=ExperimentalWarning",
    "packages/commit-lint/src/cli.ts",
    subject,
  ]);
}

it("accepts a conventional commit subject", async () => {
  const result = await lint("fix: preserve the package version");

  expect(result.stdout).toBe("valid commit subject\n");
  expect(result.stderr).toBe("");
});

it("rejects a subject without a conventional type", async () => {
  await expect(lint("update the package")).rejects.toMatchObject({
    code: 1,
    stdout: "",
    stderr: "expected a conventional commit subject\n",
  });
});
