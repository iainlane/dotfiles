import {
  getAgentDir,
  ModelRuntime,
  type ExtensionAPI,
  type ExtensionContext,
} from "@earendil-works/pi-coding-agent";
import { join } from "node:path";
import { ContextCatalogue } from "./catalogue.ts";
import {
  endpoints,
  type OpenAIProviderId,
  readAccountWindows,
} from "./catalogue-client.ts";
import { ContextController, type ContextModelSession } from "./controller.ts";
import { readChatGptCredential } from "./credential.ts";
import { readContextPolicy } from "./model.ts";
import { OpenAIContextProvider } from "./provider.ts";

function modelSession(
  ctx: ExtensionContext,
  provider: OpenAIContextProvider,
): ContextModelSession {
  const registry = ctx.modelRegistry;
  return {
    get model() {
      return ctx.model;
    },
    isIdle: () => ctx.isIdle(),
    managesModel(modelId) {
      return (
        provider.manages(registry) &&
        registry.findOfType("chat", provider.id, modelId)?.baseUrl ===
          endpoints[provider.id].baseUrl
      );
    },
    acceptsAccountWindows: () => provider.acceptsAccountWindows(registry),
    publishAccountWindows: (windows, isCurrent) =>
      provider.synchronize(registry, windows, isCurrent),
    async resolveAccountToken() {
      const auth = await registry.getProviderAuth(provider.id);
      return auth?.source === "OAuth" ? auth.auth.apiKey : undefined;
    },
  };
}

async function registerProvider(
  pi: ExtensionAPI,
  runtime: ModelRuntime,
  id: OpenAIProviderId,
): Promise<{
  controller: ContextController;
  provider: OpenAIContextProvider;
} | null> {
  const parent = runtime.getProvider(id);
  if (parent === undefined) {
    return null;
  }
  const agentDir = getAgentDir();
  const authPath = join(agentDir, "auth.json");
  const modelsPath = join(agentDir, "models.json");
  const catalogue = new ContextCatalogue({
    path: join(agentDir, `${id}-context-cache.json`),
    readCredential: () => readChatGptCredential(authPath, id),
    readWindows: (token, signal, registrationId) =>
      readAccountWindows(id, token, signal, registrationId),
    offline: process.env.PI_OFFLINE !== undefined,
  });
  const provider = new OpenAIContextProvider(id, parent, modelsPath, catalogue);
  await provider.loadSavedWindows();
  pi.registerProvider(provider.provider);
  const controller = new ContextController({
    provider: id,
    catalogue,
    controls: pi,
    readPolicy: (modelId) => readContextPolicy(modelsPath, id, modelId),
  });

  pi.on("session_start", (_event, ctx) => {
    controller.start();
    return controller.apply(modelSession(ctx, provider), "selection");
  });
  pi.on("model_select", (_event, ctx) =>
    controller.apply(modelSession(ctx, provider), "selection"),
  );
  pi.on("input", (_event, ctx) =>
    controller.apply(modelSession(ctx, provider), "input"),
  );
  pi.on("before_agent_start", (_event, ctx) =>
    controller.apply(modelSession(ctx, provider), "run-start"),
  );
  pi.on("session_shutdown", (_event, ctx) => {
    controller.cancel();
    provider.unregister(ctx.modelRegistry);
  });
  return { controller, provider };
}

export default async function openaiContextExtension(
  pi: ExtensionAPI,
): Promise<void> {
  // The CLI runtime applies models.json to the registered wrappers.
  const runtime = await ModelRuntime.create({
    modelsPath: null,
    refreshOnCreate: false,
  });
  const [openai, codex] = await Promise.all([
    registerProvider(pi, runtime, "openai"),
    registerProvider(pi, runtime, "openai-codex"),
  ]);
  pi.registerCommand("openai-context", {
    description: "Show or refresh OpenAI context limits",
    handler: async (args, ctx) => {
      const target = ctx.model?.provider === "openai-codex" ? codex : openai;
      if (target === null) {
        ctx.ui.notify("The OpenAI provider is unavailable.", "warning");
        return;
      }
      const { controller, provider } = target;
      const session = modelSession(ctx, provider);
      const action = args.trim();
      if (action === "") {
        ctx.ui.notify(await controller.status(session), "info");
        return;
      }
      if (action !== "refresh") {
        ctx.ui.notify("Usage: /openai-context [refresh]", "warning");
        return;
      }

      const result = await controller.refresh(session);
      if (result === undefined) {
        return;
      }
      if ("error" in result) {
        ctx.ui.notify(result.error, "warning");
        return;
      }
      ctx.ui.notify("ChatGPT account catalogue refreshed.", "info");
    },
  });
}
