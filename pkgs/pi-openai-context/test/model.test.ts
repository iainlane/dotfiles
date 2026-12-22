import type { Model } from "@earendil-works/pi-ai";
import {
  DefaultResourceLoader,
  SettingsManager,
  shouldCompact,
} from "@earendil-works/pi-coding-agent";
import { createHash } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { assert, expect, it, vi } from "vitest";
import { writeCatalogue } from "#openai-context/cache.ts";
import openaiContextExtension from "#openai-context/extension.ts";
import {
  adjustContext,
  readContextPolicy,
  restoreContext,
} from "#openai-context/model.ts";

it.each(["openai", "openai-codex"])(
  "registers cached context limits for %s before Pi refreshes the model runtime",
  async (id) => {
    const directory = await mkdtemp(join(tmpdir(), "pi-openai-startup-"));
    vi.stubEnv("PI_CODING_AGENT_DIR", directory);
    try {
      const identity = id === "openai" ? "clientId" : "accountId";
      const credential = {
        type: "oauth",
        access: "fixture",
        refresh: "fixture",
        expires: 4_102_444_800_000,
        [identity]: "fixture",
      } as const;
      const modelId = "gpt-6.3-astra";
      await Promise.all([
        writeFile(
          join(directory, "auth.json"),
          JSON.stringify({ [id]: credential }),
        ),
        writeCatalogue(join(directory, `${id}-context-cache.json`), {
          grant: createHash("sha256").update("fixture").digest("hex"),
          refreshAfter: Date.now() + 60_000,
          contextWindows: new Map([[modelId, 530_000]]),
        }),
      ]);
      const loader = new DefaultResourceLoader({
        cwd: directory,
        agentDir: directory,
        extensionFactories: [openaiContextExtension],
        noExtensions: true,
        noSkills: true,
        noPromptTemplates: true,
        noThemes: true,
        noContextFiles: true,
      });
      await loader.reload();
      const { runtime, errors } = loader.getExtensions();
      expect(errors).toStrictEqual([]);
      const provider = runtime.pendingNativeProviderRegistrations.find(
        (registration) => registration.provider.id === id,
      )?.provider;
      if (provider === undefined) {
        throw new Error("The extension did not register the OpenAI provider.");
      }
      const model = provider.getModels().find((entry) => entry.id === modelId);
      if (model === undefined) {
        throw new Error(`The OpenAI provider did not include ${modelId}.`);
      }
      const apiKey = { type: "api_key", key: "fixture" } as const;
      expect({
        initial: model.contextWindow,
        oauth: provider.filterModels?.([model], credential)[0]?.contextWindow,
        apiKey: provider.filterModels?.([model], apiKey)[0]?.contextWindow,
        otherLogin: provider.filterModels?.([model], {
          ...credential,
          [identity]: "another-login",
        })[0]?.contextWindow,
      }).toStrictEqual({
        initial: 530_000,
        oauth: 530_000,
        apiKey: 272_000,
        otherLogin: 272_000,
      });
    } finally {
      vi.unstubAllEnvs();
      await rm(directory, { force: true, recursive: true });
    }
  },
);

const base: Model<"openai-responses"> = {
  id: "astra",
  name: "Astra",
  provider: "openai",
  api: "openai-responses",
  baseUrl: "https://api.openai.com/v1",
  reasoning: true,
  input: ["text"],
  cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
  contextWindow: 272_000,
  maxTokens: 128_000,
};

it("applies only windows with room for input", () => {
  const advertised = base.maxTokens + base.contextWindow;
  const adjusted = adjustContext(
    base,
    { contextWindow: advertised },
    "account",
  );
  expect(adjusted && restoreContext(adjusted)).toStrictEqual(base);
  expect([
    adjustContext(base, { contextWindow: base.contextWindow }, "account"),
    adjustContext(base, { contextWindow: base.maxTokens }, "account"),
    adjusted,
  ]).toStrictEqual([base, undefined, { ...base, contextWindow: advertised }]);
});

it("tracks the account window in Pi's native compaction checks", () => {
  const settings = SettingsManager.inMemory({
    compaction: { reserveTokens: 16_384, keepRecentTokens: 20_000 },
  });
  const explicit = SettingsManager.inMemory({
    compaction: {
      modelOverrides: { "openai/astra": { reserveTokens: 32_000 } },
    },
  });
  const initial = adjustContext(
    base,
    { contextWindow: base.contextWindow },
    "account",
  );
  assert.isDefined(initial);
  const refreshed = adjustContext(
    initial,
    { contextWindow: 872_000 },
    "account",
    "registry",
  );
  assert.isDefined(refreshed);
  const model = { ...refreshed };
  const policy = settings.getCompactionSettings(model);
  const manual = adjustContext(model, { contextWindow: 400_000 }, "override");
  assert.isDefined(manual);
  expect({
    initial: settings.getCompactionReserveTokens(initial),
    refreshed: policy,
    atThreshold: shouldCompact(784_800, model.contextWindow, policy),
    aboveThreshold: shouldCompact(784_801, model.contextWindow, policy),
    explicit: explicit.getCompactionReserveTokens(model),
    manual: settings.getCompactionReserveTokens(manual),
    restored: settings.getCompactionReserveTokens(restoreContext(model)),
  }).toStrictEqual({
    initial: 27_200,
    refreshed: {
      enabled: true,
      reserveTokens: 87_200,
      keepRecentTokens: 20_000,
    },
    atThreshold: false,
    aboveThreshold: true,
    explicit: 32_000,
    manual: 16_384,
    restored: 16_384,
  });
});

it("recognises explicit context settings in the current models.json", async () => {
  const directory = await mkdtemp(join(tmpdir(), "pi-openai-models-"));
  const path = join(directory, "models.json");
  try {
    const absent = (await readContextPolicy(path, "openai", "sol")).kind;
    await writeFile(
      path,
      `{
      // A model's configured window wins.
      "providers": { "openai": {
        "modelOverrides": { "sol": { "contextWindow": 400000 }, "other": { "name": "test // label" } },
        "models": [{ "id": "custom" },],
      }, "openai-codex": {
        "modelOverrides": { "other": { "contextWindow": 300000 } },
      }, }
    }`,
    );
    const configured = await Promise.all(
      ["sol", "other", "custom"].map(
        async (id) => (await readContextPolicy(path, "openai", id)).kind,
      ),
    );
    const codex = await Promise.all(
      ["sol", "other"].map((id) => readContextPolicy(path, "openai-codex", id)),
    );
    await writeFile(path, "{}");
    const invalid = (await readContextPolicy(path, "openai", "sol")).kind;
    await writeFile(path, '{"providers":{}}');
    const removed = (await readContextPolicy(path, "openai", "sol")).kind;
    expect({ absent, configured, codex, invalid, removed }).toStrictEqual({
      absent: "automatic",
      configured: ["override", "automatic", "configured"],
      codex: [
        { kind: "automatic" },
        { kind: "override", limits: { contextWindow: 300_000 } },
      ],
      invalid: "unavailable",
      removed: "automatic",
    });
  } finally {
    await rm(directory, { force: true, recursive: true });
  }
});
