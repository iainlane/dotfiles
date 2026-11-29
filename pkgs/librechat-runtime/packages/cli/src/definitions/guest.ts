import {
  argument,
  command,
  description,
  extend,
  name,
  option,
  route,
  schema,
  toggle,
} from "@bomb.sh/router";
import { z } from "zod";
import {
  archiveArguments,
  ArchiveArgumentsError,
} from "@dotfiles/librechat-runtime/archive-arguments";
import { ArchiveArgumentsUsageError } from "#cli/application/guest-errors";

export const fileSchema = z.string().min(1);
const countSchema = z.number().int().min(0).max(500);

type Description = ReturnType<typeof description>;
type DescribedToggle<N extends string> = ReturnType<
  typeof toggle<N, [Description]>
>;
type Argument<N extends string, S extends z.ZodType> = ReturnType<
  typeof argument<N, [ReturnType<typeof schema<S>>]>
>;
type Option<N extends string, S extends z.ZodType> = ReturnType<
  typeof option<N, [ReturnType<typeof schema<S>>]>
>;
type YesOption = DescribedToggle<"yes">;
type Text = z.ZodOptional<z.ZodString>;
type Count = z.ZodOptional<z.ZodNumber>;
type ArchiveOptions = ReturnType<
  typeof extend<[YesOption, DescribedToggle<"json">, Option<"limit", Count>]>
>;
type SearchCommand = ReturnType<
  typeof command<
    "search",
    [
      Description,
      ArchiveOptions,
      Argument<"value", Text>,
      ReturnType<typeof toggle<"hybrid", []>>,
      Option<"context", Count>,
      Option<"project", Text>,
      Option<"agent", Text>,
      Option<"in", Text>,
      Option<"excludeSession", Text>,
    ]
  >
>;
type MessagesCommand = ReturnType<
  typeof command<
    "messages",
    [
      Description,
      ArchiveOptions,
      Argument<"value", Text>,
      Option<"from", Count>,
      Option<"direction", Text>,
      Option<"around", Count>,
      Option<"before", Count>,
      Option<"after", Count>,
      Option<"role", Text>,
    ]
  >
>;
type SessionRoute = ReturnType<
  typeof route<"session", [YesOption, SearchCommand, MessagesCommand]>
>;

export const yes: YesOption = toggle(
  name("yes"),
  description("Accept confirmations; missing inputs are still required."),
);
const archiveOptions = extend(
  yes,
  toggle(
    name("json"),
    description("Return the archive broker's JSON response."),
  ),
  option(name("limit"), schema(countSchema.min(1).optional())),
);
export const guestCommand: ReturnType<
  typeof command<
    "guest",
    [Description, YesOption, Argument<"file", z.ZodString>]
  >
> = command(
  name("guest"),
  description("Start the guest service."),
  yes,
  argument(name("file"), schema(fileSchema)),
);

export const archiveRoute: ReturnType<
  typeof route<"archive", [Description, YesOption, SessionRoute]>
> = route(
  name("archive"),
  description("Query the read-only conversation archive."),
  yes,
  route(
    name("session"),
    yes,
    command(
      name("search"),
      description("Search archived sessions."),
      archiveOptions,
      argument(name("value"), schema(z.string().max(4096).optional())),
      toggle(name("hybrid")),
      option(name("context"), schema(countSchema.optional())),
      option(name("project"), schema(z.string().optional())),
      option(name("agent"), schema(z.string().optional())),
      option(name("in"), schema(z.string().optional())),
      option(name("excludeSession"), schema(z.string().optional())),
    ),
    command(
      name("messages"),
      description("Read archived session messages."),
      archiveOptions,
      argument(name("value"), schema(z.string().max(4096).optional())),
      option(name("from"), schema(countSchema.optional())),
      option(name("direction"), schema(z.string().optional())),
      option(name("around"), schema(countSchema.optional())),
      option(name("before"), schema(countSchema.optional())),
      option(name("after"), schema(countSchema.optional())),
      option(name("role"), schema(z.string().optional())),
    ),
  ),
);

export function archiveQuery(
  operation: "search" | "messages",
  values: Readonly<Record<string, string | number | boolean | undefined>>,
  literals: Iterable<{ text: string }>,
): string[] {
  const escaped = Array.from(literals, (literal) => literal.text);
  const value = values.value;
  const positionals = value === undefined ? escaped : [value, ...escaped];
  const args = ["session", operation];

  for (const [key, supplied] of Object.entries(values)) {
    if (
      ["value", "yes", "json"].includes(key) ||
      supplied === undefined ||
      supplied === false
    ) {
      continue;
    }

    args.push(`--${key === "excludeSession" ? "exclude-session" : key}`);
    if (supplied !== true) {
      args.push(String(supplied));
    }
  }

  args.push("--", ...positionals.map(String));
  try {
    return archiveArguments(args);
  } catch (cause) {
    if (cause instanceof ArchiveArgumentsError) {
      throw new ArchiveArgumentsUsageError(cause);
    }
    throw cause;
  }
}

export function guestExamples(program: string, routeName: string): string[] {
  const examples: Readonly<Record<string, string[]>> = {
    "/": [`${program} guest ./specification.json`],
    "/guest": [`${program} guest ./specification.json`],
    "/archive/session/search": [
      `${program} archive session search 'search text' --limit 50`,
    ],
    "/archive/session/messages": [
      `${program} archive session messages SESSION_ID --limit 50`,
    ],
  };
  return examples[routeName] ?? [];
}
