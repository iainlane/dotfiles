import { setTimeout as delay } from "node:timers/promises";

enum ExitCode {
  Valid = 0,
  Invalid = 1,
}

await delay(Number(process.env.CUPBOARD_FIXTURE_STARTUP_DELAY_MS ?? 0));

const subject = process.argv[2] ?? "";
if (/^(feat|fix|test): .+/.test(subject)) {
  console.log("valid commit subject");
  process.exitCode = ExitCode.Valid;
} else {
  console.error("expected a conventional commit subject");
  process.exitCode = ExitCode.Invalid;
}
