import {
  CancelledError,
  DeploymentMissingError,
  OperationalError,
  UsageError,
} from "#cli/application/errors";
import {
  passwordInput,
  passwordResetEmail,
  requireBootstrapOptions,
  requirePasswordResetOptions,
  resolveBootstrapInputs,
  resolveWorkspaceInput,
} from "#cli/application/inputs";
import type { CommandDependencies } from "#cli/application/ports";
import {
  parseCommand,
  type CommandIntent,
  type EntryPoint,
} from "#cli/definitions/commands";

export interface CommandResult {
  status: number;
  forceExit: boolean;
}

function deploymentFile(
  manifest: string | undefined,
  dependencies: CommandDependencies,
): string {
  const file = manifest ?? dependencies.manifest;
  if (file === undefined) {
    throw new DeploymentMissingError();
  }
  return file;
}

async function execute(
  intent: CommandIntent,
  entry: EntryPoint,
  dependencies: CommandDependencies,
): Promise<void> {
  const { presentation, services } = dependencies;
  switch (intent.kind) {
    case "help":
    case "version":
      dependencies.writeOutput(`${intent.text}\n`);
      return;
    case "bootstrap": {
      requireBootstrapOptions(intent, presentation);
      presentation.intro("LibreChat bootstrap");
      const deployment = await dependencies.openDeployment(
        deploymentFile(intent.manifest, dependencies),
      );
      const { input, existing } = await resolveBootstrapInputs(intent, {
        accounts: deployment.accounts,
        files: dependencies.files,
        prompts: presentation,
      });
      await presentation.progress(
        "Provisioning your account and personal agents",
        () => deployment.accounts.bootstrap(input),
      );
      if (presentation.interactive) {
        presentation.success(
          existing
            ? "Display name and personal agents updated."
            : "Administrator and personal agents created.",
        );
        if (existing) {
          presentation.info("The existing password was preserved.");
        }
        presentation.outro(
          existing
            ? "Bootstrap completed."
            : `Open ${deployment.url} and sign in.`,
        );
        return;
      }
      dependencies.writeOutput("LibreChat account bootstrap completed.\n");
      return;
    }
    case "reset-password": {
      requirePasswordResetOptions(intent, presentation);
      presentation.intro("Reset LibreChat password");
      const deployment = await dependencies.openDeployment(
        deploymentFile(intent.manifest, dependencies),
      );
      const email = await passwordResetEmail(intent, deployment.accounts);
      if (presentation.interactive) {
        presentation.info(
          `Password reset for ${email} will revoke existing sessions and passkeys.`,
        );
      }
      const password = await passwordInput(intent, {
        accounts: deployment.accounts,
        files: dependencies.files,
        prompts: presentation,
      });
      await presentation.progress("Resetting the account password", () =>
        deployment.accounts.resetPassword(email, password),
      );
      if (presentation.interactive) {
        presentation.outro("LibreChat password reset.");
        return;
      }
      dependencies.writeOutput("LibreChat password reset.\n");
      return;
    }
    case "reset": {
      presentation.intro("Reset conversation workspace");
      const conversation = await resolveWorkspaceInput(intent, presentation);
      const deployment = await dependencies.openDeployment(
        deploymentFile(intent.manifest, dependencies),
      );
      await presentation.progress("Deleting the conversation workspace", () =>
        deployment.resetWorkspace(conversation),
      );
      if (entry === "runtime") {
        return;
      }
      if (presentation.interactive) {
        presentation.outro(
          "Workspace deleted. The next workspace operation creates a fresh workspace.",
        );
        return;
      }
      dependencies.writeOutput("Workspace deleted.\n");
      return;
    }
    case "serve":
      await services.serve(intent.file, dependencies.logger);
      return;
    case "guest":
      await services.guest(intent.file, dependencies.logger);
      return;
    case "hook":
      await services.hook(intent.file);
      return;
    case "archive":
      dependencies.writeOutput(await services.archive(intent.query));
  }
}

export async function runCommand(
  args: string[],
  entry: EntryPoint,
  dependencies: CommandDependencies,
): Promise<CommandResult> {
  let logger = dependencies.logger;
  let forceExit = false;
  let service = false;
  let failure = "LibreChat command failed. Check the service logs.";
  try {
    const intent = parseCommand(args, entry);
    logger = logger.with({ command: intent.kind });
    forceExit = intent.kind === "bootstrap" || intent.kind === "reset-password";
    service = intent.kind === "serve" || intent.kind === "guest";
    if (intent.kind === "bootstrap") {
      failure =
        "Could not bootstrap LibreChat. Check that the LibreChat services are running and consult their logs.";
    }
    await execute(intent, entry, { ...dependencies, logger });
    return { status: 0, forceExit };
  } catch (error) {
    if (error instanceof CancelledError) {
      dependencies.presentation.cancel(error.message);
      return { status: error.status, forceExit };
    }
    dependencies.reportDiagnostics(error, service, logger);
    if (error instanceof UsageError || error instanceof OperationalError) {
      dependencies.presentation.error(error.message);
      return { status: error.status, forceExit };
    }
    dependencies.presentation.error(failure);
    return { status: 1, forceExit };
  }
}
