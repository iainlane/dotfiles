import type { Logger } from "@logtape/logtape";
import { errorDiagnostic } from "@dotfiles/librechat-runtime/diagnostics";
import { NodeProcessRunner } from "@dotfiles/librechat-runtime/processes";
import { readCredential } from "@dotfiles/librechat-runtime/private-files";
import { operational } from "#cli/application/command-errors";
import {
  ArchiveHttpError,
  ArchiveQueryError,
  GuestOperationError,
  GuestStartupError,
} from "#cli/application/guest-errors";
import type { FileAccess } from "#cli/application/ports";

interface GuestEffects {
  files: FileAccess;
  http: typeof globalThis.fetch;
  brokerToken: string | undefined;
  secrets: readonly string[];
}

export async function runGuest(
  file: string,
  logger: Logger,
  effects: GuestEffects,
): Promise<void> {
  const guestLogger = logger.with({ service: "guest" });
  const onError = (cause: unknown): void => {
    guestLogger.error("Guest operation failed", {
      event: "librechat-service-error",
      error: errorDiagnostic(new GuestOperationError(cause), effects.secrets),
    });
  };
  await operational(GuestStartupError, async () => {
    const { guestHttpService, guestSpecificationSchema, NodeGuestOperations } =
      await import("@dotfiles/librechat-runtime/guest");
    const { GuestDataDirectory } =
      await import("@dotfiles/librechat-runtime/guest-data");
    const { GuestRunner } =
      await import("@dotfiles/librechat-runtime/guest-runner");
    const specification = guestSpecificationSchema.parse(
      JSON.parse(await effects.files.readText(file)),
    );
    const processes = new NodeProcessRunner({
      PATH: "/run/current-system/sw/bin",
      HOME: "/root",
    });
    const operations = new NodeGuestOperations(specification, processes, {
      fetch: effects.http,
      data: GuestDataDirectory.local(),
      runner: GuestRunner.local(),
      onError,
    });
    const server = guestHttpService(operations, onError);
    server.on("error", (error) => {
      onError(error);
      process.exitCode = 1;
    });
    server.listen(8080, "0.0.0.0");
  });
}

export async function queryArchive(
  query: string[],
  effects: Pick<GuestEffects, "brokerToken" | "http">,
): Promise<string> {
  return await operational(ArchiveQueryError, async () => {
    const token =
      effects.brokerToken ??
      (await readCredential(
        "/run/librechat-guest/archive-token",
        "Generated service",
      ));
    const response = await effects.http("http://10.0.2.102:3194/query", {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(query),
      signal: AbortSignal.timeout(30_000),
    });
    if (!response.ok) {
      await response.body?.cancel();
      throw new ArchiveHttpError(response.status);
    }
    return await response.text();
  });
}
