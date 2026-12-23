import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, expect, it } from "vitest";
import { GuestDataDirectory } from "#runtime/guest/guest-data";

let root: string;
let current: string;
let kept: string;
let data: GuestDataDirectory;

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "librechat-guest-data-"));
  current = join(root, "session");
  kept = join(root, "kept");
  data = new GuestDataDirectory({ current, kept });
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

async function runnerStarts(): Promise<void> {
  await rm(current, { recursive: true, force: true });
  await mkdir(current);
}

async function contents(): Promise<unknown> {
  const names = await readdir(current);

  return {
    directories: await readdir(root),
    files: await Promise.all(
      names.map(async (name) => ({
        name,
        text: await readFile(join(current, name), "utf8"),
      })),
    ),
  };
}

it("keeps files while the runner clears its workspace", async () => {
  await mkdir(current);
  await writeFile(join(current, "result.txt"), "result");

  await data.keep();
  await runnerStarts();
  await data.restore();

  expect(await contents()).toStrictEqual({
    directories: ["session"],
    files: [{ name: "result.txt", text: "result" }],
  });
});

it("keeps files when an earlier start stopped before restoring them", async () => {
  await mkdir(current);
  await writeFile(join(current, "result.txt"), "result");
  await data.keep();
  await runnerStarts();

  await data.keep();
  await runnerStarts();
  await data.restore();

  expect(await contents()).toStrictEqual({
    directories: ["session"],
    files: [{ name: "result.txt", text: "result" }],
  });
});

it("leaves the runner's directory in place on the first start", async () => {
  await data.keep();
  await runnerStarts();
  await data.restore();

  expect(await contents()).toStrictEqual({
    directories: ["session"],
    files: [],
  });
});
