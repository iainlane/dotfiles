import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { createSessionFooter } from "#footer/application/extension.ts";
import { nodeRuntime } from "#footer/application/node-runtime.ts";
import { FileClock } from "#test/fixtures/clock.ts";

// The footer retries a failed Git read only when the fixture clock advances,
// which a test does once, at the end. A read that exceeds the 3 s Git timeout
// on a busy machine would otherwise leave the footer showing the error.
async function readGit(cwd: string, now: number, attempts = 3) {
  try {
    return await nodeRuntime.readGit(cwd, now);
  } catch (error) {
    if (attempts <= 1) {
      throw error;
    }

    return readGit(cwd, now, attempts - 1);
  }
}

/** The session footer with the production runtime and the test's clock. */
export default function footer(pi: ExtensionAPI): void {
  createSessionFooter({
    homeDirectory: nodeRuntime.homeDirectory,
    get settingsPath() {
      return nodeRuntime.settingsPath;
    },
    settingsStore: nodeRuntime.settingsStore,
    requestId: () => nodeRuntime.requestId(),
    readGit: (cwd, now) => readGit(cwd, now),
    reportError: nodeRuntime.reportError,
    clock: new FileClock(),
  })(pi);
}
