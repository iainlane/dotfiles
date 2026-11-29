import { configureSync, getLogger, type Logger } from "@logtape/logtape";
import { diagnosticSink } from "@dotfiles/librechat-runtime/logging";

export function writeError(text: string): void {
  process.stderr.write(text);
}

export function environmentSecrets(
  environment: Record<string, string | undefined>,
): string[] {
  return Object.entries(environment)
    .filter(([key]) =>
      /password|secret|token|api[_-]?key|private[_-]?key/iu.test(key),
    )
    .flatMap(([, value]) =>
      value === undefined || value.length === 0 ? [] : [value],
    );
}

export function configureLogging(
  entry: string,
  secrets: readonly string[],
): Logger {
  configureSync({
    sinks: {
      stderr: diagnosticSink({
        write: writeError,
        terminal: process.stderr.isTTY,
        secrets,
      }),
    },
    loggers: [
      { category: ["librechat"], lowestLevel: "info", sinks: ["stderr"] },
      {
        category: ["logtape", "meta"],
        lowestLevel: "warning",
        sinks: ["stderr"],
      },
    ],
  });
  return getLogger(["librechat"]).with({ entryPoint: entry });
}
