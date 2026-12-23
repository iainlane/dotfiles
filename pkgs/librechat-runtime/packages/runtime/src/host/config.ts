import type { HostManifest } from "#runtime/host/manifest";
import { OllamaEndpointError } from "#runtime/platform/errors";
import {
  readCredential,
  syncParent,
  writePrivateFile,
  type CredentialReader,
} from "#runtime/platform/private-files";
export {
  readCredential,
  writePrivateFile,
  writePrivateJson,
  type CredentialReader,
} from "#runtime/platform/private-files";
import { randomBytes } from "node:crypto";
import { link, mkdir, rm } from "node:fs/promises";
import { dirname } from "node:path";
import { z } from "zod";

interface ChatPromptConfiguration {
  library: {
    id: string;
    name: string;
    description: string;
    prompt: string;
  }[];
  defaultChatPrompt: string;
}

export function configureChatPrompts(prompt: string): ChatPromptConfiguration {
  const id = "general-assistant";

  return {
    library: [
      {
        id,
        name: "General assistant",
        description: "A general assistant for everyday conversations.",
        prompt,
      },
    ],
    defaultChatPrompt: id,
  };
}

interface InterfaceConfiguration {
  modelSelect: true;
  defaultEnabledTools: string[];
  defaultMCPServers: string[];
}

export function configureInterface(
  retrieval: boolean,
  mcpServers: readonly string[],
): InterfaceConfiguration {
  return {
    modelSelect: true,
    defaultMCPServers: [...mcpServers],
    defaultEnabledTools: [
      "execute_code",
      "skills",
      ...(retrieval ? ["file_search"] : []),
    ],
  };
}

interface LocalMcpServer {
  type: "streamable-http";
  url: string;
  requiresOAuth: false;
  headers: { Authorization: string };
  requestHeaders: {
    "X-LibreChat-User-ID": string;
    "X-LibreChat-Conversation-ID": string;
  };
  serverInstructions: boolean;
}

export function configureLocalMcp(
  servers: readonly string[],
  controllerPort = 3193,
): {
  mcpServers: Record<string, LocalMcpServer>;
  mcpSettings: { allowedAddresses: string[] };
} {
  const mcpServers = Object.fromEntries(
    servers.map((name): [string, LocalMcpServer] => [
      name,
      {
        type: "streamable-http",
        url: `http://127.0.0.1:${controllerPort}/mcp/${name}`,
        requiresOAuth: false,
        headers: { Authorization: "Bearer ${LIBRECHAT_MCP_TOKEN}" },
        requestHeaders: {
          "X-LibreChat-User-ID": "{{LIBRECHAT_USER_ID}}",
          "X-LibreChat-Conversation-ID": "{{LIBRECHAT_BODY_CONVERSATIONID}}",
        },
        serverInstructions: true,
      },
    ]),
  );

  return {
    mcpServers,
    mcpSettings: {
      allowedAddresses:
        servers.length === 0 ? [] : [`127.0.0.1:${controllerPort}`],
    },
  };
}

const headersSchema = z.record(z.string(), z.string()).default({});

interface RemoteMcpConfiguration {
  mcpServers: HostManifest["mcpServers"];
  environment: Record<string, string>;
}

export async function configureRemoteMcp(
  servers: HostManifest["mcpServers"],
  headerFiles: HostManifest["mcpHeaderFiles"],
  readKey: CredentialReader = readCredential,
): Promise<RemoteMcpConfiguration> {
  const headers = await Promise.all(
    Object.entries(headerFiles)
      .flatMap(([server, sources]) =>
        Object.entries(sources).map(([name, source]) => ({
          server,
          name,
          source,
        })),
      )
      .map(async ({ server, name, source }, index) => ({
        server,
        name,
        prefix: source.prefix,
        variable: `LIBRECHAT_MCP_HEADER_${index}`,
        value: await readKey(source.file, "Generated service"),
      })),
  );

  const mcpServers = structuredClone(servers);

  for (const { server, name, prefix, variable } of headers) {
    const configured = mcpServers[server];

    mcpServers[server] = {
      ...configured,
      headers: {
        ...headersSchema.parse(configured?.headers),
        [name]: `${prefix}\${${variable}}`,
      },
    };
  }

  return {
    mcpServers,
    environment: Object.fromEntries(
      headers.map(({ variable, value }) => [variable, value]),
    ),
  };
}

export interface ProviderOptions {
  ollamaUrl?: string | null;
  openaiKeyFile?: string | null;
  anthropicKeyFile?: string | null;
  openrouterKeyFile?: string | null;
}

export function hasEmbeddingProvider(options: ProviderOptions): boolean {
  return (
    typeof options.ollamaUrl === "string" ||
    typeof options.openaiKeyFile === "string"
  );
}

interface CustomEndpoint {
  name: string;
  apiKey: string;
  baseURL: string;
  models: { default: string[]; fetch: boolean };
  modelDisplayLabel: string;
}

export interface ProviderConfiguration {
  endpoints: { custom: CustomEndpoint[] };
  environment: Record<string, string>;
}

export async function configureProviders(
  options: ProviderOptions,
  readKey: CredentialReader = readCredential,
): Promise<ProviderConfiguration> {
  const environment: Record<string, string> = {};

  const enabled = ["agents"];

  const custom: CustomEndpoint[] = [];

  const providers = [
    ["OpenAI", "OPENAI_API_KEY", options.openaiKeyFile, "openAI"],
    ["Anthropic", "ANTHROPIC_API_KEY", options.anthropicKeyFile, "anthropic"],
    ["OpenRouter", "OPENROUTER_API_KEY", options.openrouterKeyFile, "custom"],
  ] as const;

  const credentials = await Promise.all(
    providers.map(async ([name, variable, file, endpoint]) => {
      if (file === null || file === undefined) {
        return null;
      }

      return { variable, endpoint, key: await readKey(file, name) };
    }),
  );

  for (const credential of credentials) {
    if (credential === null) {
      continue;
    }

    const { variable, endpoint, key } = credential;
    environment[variable] = key;

    enabled.push(endpoint);
  }

  if (options.ollamaUrl !== null && options.ollamaUrl !== undefined) {
    const url = URL.parse(options.ollamaUrl);

    if (
      url === null ||
      !["http:", "https:"].includes(url.protocol) ||
      url.username ||
      url.password ||
      url.search ||
      url.hash
    ) {
      throw new OllamaEndpointError();
    }

    custom.push({
      name: "Ollama",
      apiKey: "ollama",
      baseURL: `${url.href.replace(/\/+$/u, "")}/v1`,
      models: { default: [], fetch: true },
      modelDisplayLabel: "Ollama",
    });
  }

  if (
    options.openrouterKeyFile !== null &&
    options.openrouterKeyFile !== undefined
  ) {
    custom.push({
      name: "OpenRouter",
      apiKey: "${OPENROUTER_API_KEY}",
      baseURL: "https://openrouter.ai/api/v1",
      models: { default: [], fetch: true },
      modelDisplayLabel: "OpenRouter",
    });
  }

  if (custom.length > 0) {
    enabled.push("custom");
  }

  environment.ENDPOINTS = [...new Set(enabled)].join(",");

  return { endpoints: { custom }, environment };
}

export async function persistentSecret(file: string): Promise<string> {
  await mkdir(dirname(file), { recursive: true, mode: 0o700 });

  const temporary = `${file}.${randomBytes(12).toString("hex")}.tmp`;

  try {
    await writePrivateFile(temporary, randomBytes(32).toString("hex"));

    try {
      await link(temporary, file);
    } catch (error) {
      if (
        !(error instanceof Error) ||
        !("code" in error) ||
        error.code !== "EEXIST"
      ) {
        throw error;
      }
    }

    await syncParent(file);

    return await readCredential(file, "Generated service");
  } finally {
    await rm(temporary, { force: true });
  }
}
