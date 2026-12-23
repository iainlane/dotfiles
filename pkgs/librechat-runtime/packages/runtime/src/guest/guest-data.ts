import { rename, rm, stat } from "node:fs/promises";

interface GuestDataPaths {
  current: string;
  kept: string;
}

function isMissing(error: unknown): boolean {
  return error instanceof Error && "code" in error && error.code === "ENOENT";
}

/**
 * Keeps the files in `/mnt/data` when the VM boots from an existing disk. The
 * runner deletes its workspace directory each time it starts. Call `keep`
 * before starting the runner and `restore` once it is ready.
 */
export class GuestDataDirectory {
  private readonly paths: GuestDataPaths;

  constructor(paths: GuestDataPaths) {
    this.paths = paths;
  }

  static local(): GuestDataDirectory {
    return new GuestDataDirectory({
      current: "/tmp/sandbox/session",
      kept: "/var/lib/librechat-data",
    });
  }

  async keep(): Promise<void> {
    // An interrupted start leaves the files here, and the runner's directory is
    // then an empty replacement.
    if (await this.hasKept()) {
      return;
    }

    try {
      await rename(this.paths.current, this.paths.kept);
    } catch (error) {
      if (!isMissing(error)) {
        throw error;
      }
    }
  }

  async restore(): Promise<void> {
    if (!(await this.hasKept())) {
      return;
    }

    await rm(this.paths.current, { recursive: true, force: true });
    await rename(this.paths.kept, this.paths.current);
  }

  private async hasKept(): Promise<boolean> {
    try {
      await stat(this.paths.kept);

      return true;
    } catch (error) {
      if (isMissing(error)) {
        return false;
      }

      throw error;
    }
  }
}
