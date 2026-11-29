import { StatusCodes } from "http-status-codes";
import { createRequire } from "node:module";
import { EventEmitter, once } from "node:events";
import { mkdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { z } from "zod";
import {
  BootstrapAgentAlreadyExistsError,
  configuredPersonalAgents,
  personalAgentData,
  provisionAgents,
  type BootstrapInput,
  type PasswordPolicyIssue,
  type BootstrapOwner,
  type StoredAgent,
} from "#runtime/accounts/bootstrap";
import {
  AccountInspectionError,
  readAccountBinding,
} from "#runtime/accounts/inspection";
import {
  hasEmbeddingProvider,
  readCredential,
  writePrivateJson,
} from "#runtime/host/config";
import type { HostManifest } from "#runtime/host/manifest";

type NativeFunction = (...args: unknown[]) => unknown;

export class BootstrapExportError extends Error {
  readonly exportName: string;

  constructor(exportName: string) {
    super(
      `The installed LibreChat package does not provide the bootstrap export: ${exportName}`,
    );

    this.name = "BootstrapExportError";

    this.exportName = exportName;
  }
}

export class BootstrapRegistrationError extends Error {
  constructor() {
    super(
      "LibreChat refused account creation; check the email and password requirements",
    );

    this.name = "BootstrapRegistrationError";
  }
}

export class BootstrapAccountMismatchError extends Error {
  constructor() {
    super("This deployment is already bound to another personal account");

    this.name = "BootstrapAccountMismatchError";
  }
}

function nativeFunction(value: unknown): value is NativeFunction {
  return typeof value === "function";
}

function member(value: unknown, key: string): unknown {
  if (
    (typeof value !== "object" || value === null) &&
    typeof value !== "function"
  ) {
    throw new BootstrapExportError(key);
  }

  const result: unknown = Reflect.get(value, key);

  return result;
}

function invoke(value: unknown, key: string, ...args: unknown[]): unknown {
  const method = member(value, key);

  if (!nativeFunction(method)) {
    throw new BootstrapExportError(key);
  }

  return method.apply(value, args);
}

const objectId = z.coerce.string().regex(/^[a-f0-9]{24}$/u);

const ownerSchema = z
  .object({ _id: objectId, email: z.email(), tenantId: z.string().optional() })
  .transform(({ _id: userId, ...owner }) => ({ ...owner, userId }));

const agentSchema = z
  .object({
    id: z.string(),
    _id: objectId,
    author: objectId,
    provider: z.string(),
    tenantId: z.string().optional(),
  })
  .transform(({ _id: databaseId, ...agent }) => ({ ...agent, databaseId }));

function storedAgent(raw: unknown): StoredAgent {
  const agent = agentSchema.parse(raw);

  return {
    id: agent.id,
    databaseId: agent.databaseId,
    author: agent.author,
    provider: agent.provider,
    tenantId: agent.tenantId,
  };
}

async function readPreviousAccount(file: string): Promise<unknown> {
  try {
    return JSON.parse(await readFile(file, "utf8"));
  } catch (error: unknown) {
    if (error instanceof Error && "code" in error && error.code === "ENOENT") {
      return null;
    }

    throw error;
  }
}

export function passwordIssue(
  root: string,
  password: string,
): PasswordPolicyIssue | undefined {
  const require = createRequire(`${root}/package.json`);
  const validators: unknown = require(
    join(root, "api", "strategies", "validators"),
  );
  const result = z
    .discriminatedUnion("success", [
      z.object({ success: z.literal(true) }),
      z.object({
        success: z.literal(false),
        error: z.object({
          issues: z.array(
            z.object({
              code: z.string(),
              minimum: z.number().optional(),
              maximum: z.number().optional(),
            }),
          ),
        }),
      }),
    ])
    .parse(
      invoke(member(validators, "loginSchema"), "safeParse", {
        email: "policy@example.invalid",
        password,
      }),
    );
  if (result.success) {
    return undefined;
  }
  const issue = result.error.issues[0];
  if (issue?.code === "too_small" && issue.minimum !== undefined) {
    return { kind: "minimum", minimum: issue.minimum };
  }
  if (issue?.code === "too_big" && issue.maximum !== undefined) {
    return { kind: "maximum", maximum: issue.maximum };
  }
  return { kind: "rejected" };
}

function librechatRequire(root: string): NodeJS.Require {
  const require = createRequire(join(root, "package.json"));
  const aliases: unknown = require("module-alias");
  if (!nativeFunction(aliases)) {
    throw new BootstrapExportError("module-alias");
  }
  aliases({ base: join(root, "api") });
  return require;
}

async function readMongoUri(stateDirectory: string): Promise<string> {
  const connection: unknown = JSON.parse(
    await readFile(join(stateDirectory, "connection.json"), "utf8"),
  );
  return z.object({ mongoUri: z.string() }).parse(connection).mongoUri;
}

export class NativePasswordResetRevocationError extends Error {
  constructor(cause: unknown) {
    super("LibreChat password changed before credential revocation failed", {
      cause,
    });
    this.name = "NativePasswordResetRevocationError";
  }
}

export async function resetAccountPassword(
  manifest: HostManifest,
  email: string,
  password: string,
): Promise<void> {
  const binding = await readAccountBinding(manifest);
  if (binding === null) {
    throw new AccountInspectionError("unbound");
  }
  if (binding.email.toLowerCase() !== email) {
    throw new AccountInspectionError("email");
  }

  const { stateDirectory, ports, programs } = manifest;
  const [mongoUri, redisPassword] = await Promise.all([
    readMongoUri(stateDirectory),
    readCredential(
      join(stateDirectory, "secrets", "redis"),
      "Generated service",
    ),
  ]);
  process.env.MONGO_URI = mongoUri;
  process.env.LIBRECHAT_LOG_DIR = join(stateDirectory, "logs");
  process.env.USE_REDIS = "true";
  process.env.REDIS_URI = `redis://:${redisPassword}@127.0.0.1:${ports.redis}/1`;

  const root = programs.librechatRoot;
  const require = librechatRequire(root);
  require(join(root, "api", "db", "models"));

  const api: unknown = require("@librechat/api");
  const dataSchemas: unknown = require("@librechat/data-schemas");
  const mongoose: unknown = require("mongoose");
  const database: unknown = require(join(root, "api", "db", "connect"));
  const methods: unknown = require(join(root, "api", "models"));

  try {
    await Promise.resolve(invoke(database, "connectDb"));
    const owner = ownerSchema
      .nullable()
      .parse(
        await Promise.resolve(
          invoke(dataSchemas, "runAsSystem", () =>
            invoke(methods, "findUser", { email }, "_id email tenantId"),
          ),
        ),
      );
    if (owner === null || owner.userId !== binding.userId) {
      throw new AccountInspectionError("identity");
    }
    const { userId, tenantId } = owner;
    const hash = z
      .string()
      .parse(await Promise.resolve(invoke(api, "hashSecret", password)));
    const update = invoke(api, "createPasswordResetUpdate", hash);
    const tenantStorage = member(dataSchemas, "tenantStorage");

    await Promise.resolve(
      invoke(tenantStorage, "run", { tenantId, userId }, async () => {
        const updated = await Promise.resolve(
          invoke(
            methods,
            "updateUser",
            userId,
            update,
            { email },
            { preserveExpiresAt: true },
          ),
        );
        if (updated === null) {
          throw new AccountInspectionError("identity");
        }
        try {
          const revoke = async (
            operation: "deleteAllUserSessions" | "deletePasskeysByUser",
          ) => await Promise.resolve(invoke(methods, operation, userId));
          const results = await Promise.allSettled([
            revoke("deleteAllUserSessions"),
            revoke("deletePasskeysByUser"),
          ]);
          await Promise.resolve(
            invoke(methods, "awaitAuthUserDocEviction", userId),
          );
          const failed = results.find((result) => result.status === "rejected");
          if (failed !== undefined) {
            throw failed.reason;
          }
        } catch (cause) {
          throw new NativePasswordResetRevocationError(cause);
        }
      }),
    );
  } finally {
    await Promise.resolve(invoke(mongoose, "disconnect"));
  }
}

export async function bootstrapAccount(
  manifest: HostManifest,
  input: BootstrapInput,
): Promise<void> {
  const { name: displayName } = z
    .object({ name: z.string().trim().min(3).max(80) })
    .parse(input);

  const email = z.email().parse(input.email.toLowerCase());

  const accountFile = join(manifest.stateDirectory, "account.json");

  const previousRaw = await readPreviousAccount(accountFile);

  if (
    previousRaw !== null &&
    z.object({ email: z.string() }).parse(previousRaw).email !== email
  ) {
    throw new BootstrapAccountMismatchError();
  }

  const mongoUri = await readMongoUri(manifest.stateDirectory);

  await mkdir(join(manifest.stateDirectory, "logs"), {
    recursive: true,
    mode: 0o700,
  });

  const bootstrapConfiguration = join(
    manifest.stateDirectory,
    "bootstrap-config.json",
  );

  await writePrivateJson(bootstrapConfiguration, {
    version: "1.3.18",
    endpoints: { agents: {} },
  });

  process.env.CONFIG_PATH = bootstrapConfiguration;

  process.env.MONGO_URI = mongoUri;

  process.env.LIBRECHAT_LOG_DIR = join(manifest.stateDirectory, "logs");

  const require = librechatRequire(manifest.programs.librechatRoot);

  require(join(manifest.programs.librechatRoot, "api", "db", "models"));

  const database: unknown = require(
    join(manifest.programs.librechatRoot, "api", "db", "connect"),
  );

  const mongoose: unknown = require("mongoose");

  const dataSchemas: unknown = require("@librechat/data-schemas");

  const logger = member(dataSchemas, "logger");

  if (!(logger instanceof EventEmitter)) {
    throw new BootstrapExportError("logger");
  }

  try {
    invoke(logger, "info", "LibreChat bootstrap provisioning started.");

    await Promise.resolve(invoke(database, "connectDb"));

    const modelNames = z
      .array(z.string())
      .parse(invoke(mongoose, "modelNames"));

    await Promise.all(
      modelNames.map(async (name) => {
        const model = invoke(mongoose, "model", name);

        await Promise.resolve(invoke(model, "init"));
      }),
    );

    const methods: unknown = require(
      join(manifest.programs.librechatRoot, "api", "models"),
    );

    await Promise.resolve(invoke(methods, "seedDatabase"));

    const lookup = async (): Promise<unknown> =>
      await Promise.resolve(
        invoke(
          dataSchemas,
          "runAsSystem",
          async () =>
            await Promise.resolve(invoke(methods, "findUser", { email })),
        ),
      );

    let rawOwner = await lookup();

    if (rawOwner === null) {
      const password = z.string().min(1).max(512).parse(input.password);

      const auth: unknown = require(
        join(
          manifest.programs.librechatRoot,
          "api",
          "server",
          "services",
          "AuthService",
        ),
      );

      const registration = {
        email,
        name: displayName,
        password,
        confirm_password: password,
      };

      const validators: unknown = require(
        join(
          manifest.programs.librechatRoot,
          "api",
          "strategies",
          "validators",
        ),
      );

      const validation = invoke(
        member(validators, "registerSchema"),
        "safeParse",
        registration,
      );

      if (!z.object({ success: z.boolean() }).parse(validation).success) {
        throw new BootstrapRegistrationError();
      }

      const result = await Promise.resolve(
        invoke(auth, "registerUser", registration, { emailVerified: true }),
      );

      if (
        z.object({ status: z.enum(StatusCodes) }).parse(result).status !==
        StatusCodes.OK
      ) {
        throw new BootstrapRegistrationError();
      }

      rawOwner = await lookup();
    }

    const parsedOwner = ownerSchema.parse(rawOwner);

    if (
      previousRaw !== null &&
      z.object({ userId: objectId }).parse(previousRaw).userId !==
        parsedOwner.userId
    ) {
      throw new BootstrapAccountMismatchError();
    }

    const owner: BootstrapOwner = {
      userId: parsedOwner.userId,
      email: parsedOwner.email,
      tenantId: parsedOwner.tenantId,
    };

    const permissionService: unknown = require(
      join(
        manifest.programs.librechatRoot,
        "api",
        "server",
        "services",
        "PermissionService",
      ),
    );

    const tenantStorage = member(dataSchemas, "tenantStorage");

    await Promise.resolve(
      invoke(
        tenantStorage,
        "run",
        { tenantId: owner.tenantId, userId: owner.userId },
        async () => {
          z.object({ name: z.literal(displayName) }).parse(
            await Promise.resolve(
              invoke(
                methods,
                "updateUser",
                owner.userId,
                { name: displayName },
                {},
                { preserveExpiresAt: true },
              ),
            ),
          );

          await provisionAgents(
            owner,
            configuredPersonalAgents(manifest.providers, manifest.models),
            {
              load: async (id) => {
                const found = await Promise.resolve(
                  invoke(methods, "getAgent", { id }),
                );

                return found === null ? null : storedAgent(found);
              },
              create: async (agent) => {
                try {
                  return storedAgent(
                    await Promise.resolve(
                      invoke(
                        methods,
                        "createAgent",
                        personalAgentData(agent, owner, {
                          instructions: manifest.instructions,
                          servers: [
                            ...manifest.localMcpServers,
                            ...Object.keys(manifest.mcpServers),
                          ],
                          fileSearch: hasEmbeddingProvider(manifest.providers),
                        }),
                      ),
                    ),
                  );
                } catch (error) {
                  if (
                    error instanceof Error &&
                    "code" in error &&
                    error.code === 11000
                  ) {
                    throw new BootstrapAgentAlreadyExistsError();
                  }

                  throw error;
                }
              },
              setProvider: async (agent, provider) => {
                await Promise.resolve(
                  invoke(
                    methods,
                    "updateAgent",
                    {
                      id: agent.id,
                      author: owner.userId,
                      provider: agent.provider,
                    },
                    { provider },
                    { updatingUserId: owner.userId },
                  ),
                );
              },
              grantOwner: async (agent) => {
                await Promise.all(
                  [
                    ["agent", "agent_owner"],
                    ["remoteAgent", "remoteAgent_owner"],
                  ].map(
                    async ([resourceType, accessRoleId]) =>
                      await Promise.resolve(
                        invoke(permissionService, "grantPermission", {
                          principalType: "user",
                          principalId: owner.userId,
                          resourceType,
                          resourceId: agent.databaseId,
                          accessRoleId,
                          grantedBy: owner.userId,
                        }),
                      ),
                  ),
                );
              },
            },
          );
        },
      ),
    );

    await writePrivateJson(accountFile, owner);
  } finally {
    try {
      await Promise.resolve(invoke(mongoose, "disconnect"));
    } finally {
      const finished = once(logger, "finish");

      invoke(logger, "end");

      await finished;
    }
  }
}
