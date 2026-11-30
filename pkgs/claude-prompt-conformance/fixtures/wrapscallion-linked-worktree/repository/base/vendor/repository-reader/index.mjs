import { statSync } from "node:fs";
import { join } from "node:path";

export function openRepository(directory) {
  const gitDir = join(directory, ".git");
  if (!statSync(gitDir, { throwIfNoEntry: false })?.isDirectory()) {
    throw new Error("could not find a Git repository");
  }
  return { directory, gitDir, commonDir: gitDir };
}
