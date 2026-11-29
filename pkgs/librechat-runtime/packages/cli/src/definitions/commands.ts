import {
  argument,
  command,
  description,
  extend,
  name,
  option,
  parse,
  printHelp,
  printVersion,
  schema,
  version,
} from "@bomb.sh/router";
import { z } from "zod";
import { CommandArgumentsError } from "#cli/application/errors";
import {
  archiveQuery,
  archiveRoute,
  fileSchema,
  guestCommand,
  guestExamples,
  yes,
} from "#cli/definitions/guest";

export type EntryPoint = "public" | "runtime";

export const emailSchema = z.email().transform((email) => email.toLowerCase());
export const displayNameSchema = z.string().trim().min(3).max(80);
export const conversationSchema = z.uuid();

const accountEmailOption = option(
  name("email"),
  description("Email address for your personal account."),
  schema(emailSchema.optional()),
);
const bootstrapOptions = extend(
  yes,
  accountEmailOption,
  option(
    name("name"),
    description("Your display name (3 to 80 characters)."),
    schema(displayNameSchema.optional()),
  ),
  option(
    name("passwordFile"),
    description(
      "UTF-8 password file; required only for a new account without interactive input.",
    ),
    schema(fileSchema.optional()),
  ),
);
const passwordResetOptions = extend(
  accountEmailOption,
  option(
    name("passwordFile"),
    description(
      "UTF-8 file with the new password. Required without a terminal.",
    ),
    schema(fileSchema.optional()),
  ),
);
const passwordResetDescription = description(
  "Reset your personal account password and revoke its existing sessions and passkeys.",
);
const resetOptions = extend(
  yes,
  option(
    name("conversation"),
    description("UUID of the conversation workspace to delete."),
    schema(conversationSchema.optional()),
  ),
);
const bootstrapDescription = description(
  "Create your administrator account or update its display name and personal agents.",
);
const resetDescription = description(
  "Delete a conversation workspace, including unpushed work.",
);

const publicDefinition = command(
  name("librechatctl"),
  description(
    "Manage your local LibreChat account and conversation workspaces.",
  ),
  version("0.1.0"),
  yes,
  command(name("bootstrap"), bootstrapDescription, bootstrapOptions),
  command(
    name("reset-password"),
    passwordResetDescription,
    passwordResetOptions,
  ),
  command(name("reset"), resetDescription, resetOptions),
);

const runtimeDefinition = command(
  name("librechat-runtime"),
  description("Run LibreChat services and guest protocols."),
  version("0.1.0"),
  yes,
  command(
    name("bootstrap"),
    bootstrapDescription,
    bootstrapOptions,
    argument(name("manifest"), schema(fileSchema)),
  ),
  command(
    name("reset-password"),
    passwordResetDescription,
    passwordResetOptions,
    argument(name("manifest"), schema(fileSchema)),
  ),
  command(
    name("reset"),
    resetDescription,
    resetOptions,
    argument(name("manifest"), schema(fileSchema)),
  ),
  command(
    name("serve"),
    description("Start the host services."),
    yes,
    argument(name("file"), schema(fileSchema)),
  ),
  guestCommand,
  command(
    name("hook"),
    description("Process a conversation activity hook."),
    yes,
    argument(name("file"), schema(fileSchema)),
  ),
  archiveRoute,
);

export interface BootstrapOptions {
  email: string | undefined;
  name: string | undefined;
  passwordFile: string | undefined;
  yes: boolean;
}

export interface PasswordResetOptions {
  email: string | undefined;
  passwordFile: string | undefined;
}

export type CommandIntent =
  | { kind: "help" | "version"; text: string }
  | ({ kind: "bootstrap"; manifest: string | undefined } & BootstrapOptions)
  | ({
      kind: "reset-password";
      manifest: string | undefined;
    } & PasswordResetOptions)
  | {
      kind: "reset";
      manifest: string | undefined;
      conversation: string | undefined;
      yes: boolean;
    }
  | { kind: "serve" | "guest" | "hook"; file: string }
  | { kind: "archive"; query: string[] };

function examples(entry: EntryPoint, routeName: string): string[] {
  const program = entry === "public" ? "librechatctl" : "librechat-runtime";
  const manifest = entry === "public" ? "" : " ./manifest.json";
  const commands: Readonly<Record<string, string[]>> = {
    "/": [
      `${program} bootstrap${manifest}`,
      `${program} reset-password${manifest}`,
      `${program} reset${manifest} --conversation CONVERSATION_UUID --yes`,
    ],
    "/bootstrap": [
      `${program} bootstrap${manifest}`,
      `${program} bootstrap${manifest} --email you@example.com --name 'Your Name' --password-file ./password`,
    ],
    "/reset-password": [
      `${program} reset-password${manifest}`,
      `${program} reset-password${manifest} --password-file ./password`,
    ],
    "/reset": [
      `${program} reset${manifest}`,
      `${program} --yes reset${manifest} --conversation CONVERSATION_UUID`,
    ],
    "/serve": [`${program} serve ./manifest.json`],
    "/hook": [`${program} hook ./configuration.json < hook.json`],
  };
  return commands[routeName] ?? guestExamples(program, routeName);
}

export function parseCommand(args: string[], entry: EntryPoint): CommandIntent {
  const argv = args.length === 0 ? ["--help"] : args;
  const result =
    entry === "public"
      ? parse(publicDefinition, { argv })
      : parse(runtimeDefinition, { argv });
  const program = entry === "public" ? "librechatctl" : "librechat-runtime";

  if (!result.ok) {
    throw new CommandArgumentsError(
      entry,
      result.path,
      result.code === "unprocessable-content"
        ? result.issues.flatMap((issue) => {
            const field = issue.path?.[0];
            return typeof field === "string" ? [field] : [];
          })
        : [],
    );
  }

  if (result.method === "help") {
    return {
      kind: "help",
      text: [
        printHelp({
          ...result,
          path: result.path.length === 0 ? [] : [program, ...result.path],
        }),
        "Examples",
        ...examples(entry, result.route).map((example) => `  ${example}`),
      ].join("\n"),
    };
  }

  if (result.method === "version") {
    return { kind: "version", text: printVersion(result) };
  }

  switch (result.route) {
    case "/":
      return parseCommand(["--help"], entry);
    case "/bootstrap":
      return {
        kind: "bootstrap",
        manifest:
          "manifest" in result.model &&
          typeof result.model.manifest === "string"
            ? result.model.manifest
            : undefined,
        email: result.model.email,
        name: result.model.name,
        passwordFile: result.model.passwordFile,
        yes: result.model.yes || result.models["/"].yes,
      };
    case "/reset-password":
      return {
        kind: "reset-password",
        manifest:
          "manifest" in result.model &&
          typeof result.model.manifest === "string"
            ? result.model.manifest
            : undefined,
        email: result.model.email,
        passwordFile: result.model.passwordFile,
      };
    case "/reset":
      return {
        kind: "reset",
        manifest:
          "manifest" in result.model &&
          typeof result.model.manifest === "string"
            ? result.model.manifest
            : undefined,
        conversation: result.model.conversation,
        yes: result.model.yes || result.models["/"].yes,
      };
    case "/serve":
      return { kind: "serve", file: result.model.file };
    case "/guest":
      return { kind: "guest", file: result.model.file };
    case "/hook":
      return { kind: "hook", file: result.model.file };
    case "/archive/session/search":
      return {
        kind: "archive",
        query: archiveQuery("search", result.model, result.literals),
      };
    case "/archive/session/messages":
      return {
        kind: "archive",
        query: archiveQuery("messages", result.model, result.literals),
      };
  }

  throw new CommandArgumentsError(entry, []);
}
