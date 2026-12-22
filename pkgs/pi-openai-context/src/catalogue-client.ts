import { Check } from "typebox/value";
import type { AccountWindowsResult } from "./catalogue.ts";
import {
  catalogueSchema,
  modelWindowSchema,
  positiveInteger,
} from "./schemas.ts";

export const endpoints = {
  openai: {
    baseUrl: "https://api.openai.com/v1",
    api: "openai-responses",
    catalogue: "/models",
  },
  "openai-codex": {
    baseUrl: "https://chatgpt.com/backend-api",
    api: "openai-codex-responses",
    catalogue: "/codex/models?client_version=0.177.3",
  },
} as const;

export type OpenAIProviderId = keyof typeof endpoints;

export function readContextWindows(
  data: unknown,
): ReadonlyMap<string, number> | undefined {
  if (!Check(catalogueSchema, data)) {
    return undefined;
  }

  const windows = new Map<string, number>();
  for (const row of data.models) {
    if (Check(modelWindowSchema, row)) {
      const maximum = row.max_context_window;
      windows.set(
        row.slug,
        Check(positiveInteger, maximum) ? maximum : row.context_window,
      );
    }
  }
  return windows.size > 0 ? windows : undefined;
}

export async function readAccountWindows(
  provider: OpenAIProviderId,
  token: string,
  signal: AbortSignal,
  registrationId: string,
): Promise<AccountWindowsResult> {
  try {
    const { baseUrl, catalogue } = endpoints[provider];
    const headers = new Headers({ Authorization: `Bearer ${token}` });
    if (provider === "openai-codex") {
      headers.set("ChatGPT-Account-Id", registrationId);
    }
    const response = await fetch(baseUrl + catalogue, {
      headers,
      redirect: "error",
      signal,
    });
    if (!response.ok) {
      await response.body?.cancel();
      return { error: `OpenAI returned HTTP ${response.status}.` };
    }
    const data: unknown = await response.json();
    const windows = readContextWindows(data);
    return windows === undefined
      ? { error: "The account catalogue did not include any context windows." }
      : { windows };
  } catch {
    return {
      error: signal.aborted
        ? "The account catalogue request timed out or was cancelled."
        : "The account catalogue request or response could not be read.",
    };
  }
}
