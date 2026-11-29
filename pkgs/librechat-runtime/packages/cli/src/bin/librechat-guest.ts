import { readFile } from "node:fs/promises";
import {
  command,
  description,
  name,
  parse,
  printHelp,
  printVersion,
  version,
} from "@bomb.sh/router";
import { disposeSync } from "@logtape/logtape";
import { UsageError } from "#cli/application/command-errors";
import { queryArchive, runGuest } from "#cli/adapters/guest";
import {
  archiveQuery,
  archiveRoute,
  guestCommand,
  guestExamples,
  yes,
} from "#cli/definitions/guest";
import { ErrorReporter } from "#cli/presentation/errors";
import {
  configureLogging,
  environmentSecrets,
  writeError,
} from "#cli/presentation/logging";

const program = "librechat-guest";
const definition = command(
  name(program),
  description(
    "Run the LibreChat guest service and query the conversation archive.",
  ),
  version("0.1.0"),
  yes,
  guestCommand,
  archiveRoute,
);

async function main(argv: string[]): Promise<void> {
  const result = parse(definition, {
    argv: argv.length === 0 ? ["--help"] : argv,
  });
  if (!result.ok) {
    const help = [program, ...result.path, "--help"].join(" ");
    writeError(`Error: Invalid arguments. Run ${help} for usage.\n`);
    process.exitCode = 2;
    return;
  }
  if (result.method === "help") {
    const help = printHelp({
      ...result,
      path: result.path.length === 0 ? [] : [program, ...result.path],
    });
    const examples = guestExamples(program, result.route);
    process.stdout.write(
      [
        help,
        ...(examples.length === 0
          ? []
          : ["Examples", ...examples.map((example) => `  ${example}`)]),
        "",
      ].join("\n"),
    );
    return;
  }
  if (result.method === "version") {
    process.stdout.write(`${printVersion(result)}\n`);
    return;
  }

  const secrets = environmentSecrets(process.env);
  const logger = configureLogging("runtime", secrets).with({
    command: result.route === "/guest" ? "guest" : "archive",
  });
  try {
    const effects = {
      files: { readText: async (file: string) => await readFile(file, "utf8") },
      http: globalThis.fetch,
      brokerToken: process.env.AGENTSVIEW_BROKER_TOKEN,
      secrets,
    };
    switch (result.route) {
      case "/guest":
        await runGuest(result.model.file, logger, effects);
        return;
      case "/archive/session/search":
      case "/archive/session/messages": {
        const operation =
          result.route === "/archive/session/search" ? "search" : "messages";
        const query = archiveQuery(operation, result.model, result.literals);
        const response = await queryArchive(query, effects);
        process.stdout.write(`${response}\n`);
        return;
      }
      case "/":
        await main(["--help"]);
    }
  } catch (error) {
    const reporter = new ErrorReporter({
      logger,
      diagnostics:
        result.route === "/guest" || process.env.LIBRECHAT_DIAGNOSTICS === "1",
      secrets,
      write: writeError,
    });
    reporter.report(error);
    process.exitCode = error instanceof UsageError ? error.status : 1;
  } finally {
    disposeSync();
  }
}

await main(process.argv.slice(2));
