import { readFile } from "node:fs/promises";
import { Type } from "typebox";
import { Check } from "typebox/value";
import type { OpenAIProviderId } from "./catalogue-client.ts";
import { chatGptCredentialSchema } from "./schemas.ts";

interface ChatGptCredential {
  registrationId: string;
  access: string;
}

export type CredentialRead =
  | { status: "present"; credential: ChatGptCredential }
  | { status: "absent" }
  | { status: "unavailable" };

const authSchema = Type.Record(Type.String(), Type.Unknown());
const apiKeySchema = Type.Object({ type: Type.Literal("api_key") });

export function classifyCredential(
  value: unknown,
  provider: OpenAIProviderId,
): CredentialRead {
  if (value === undefined || Check(apiKeySchema, value)) {
    return { status: "absent" };
  }
  if (!Check(chatGptCredentialSchema, value)) {
    return { status: "unavailable" };
  }
  const key = provider === "openai" ? "clientId" : "accountId";
  const registrationId = value[key];
  return typeof registrationId === "string" && registrationId.length > 0
    ? {
        status: "present",
        credential: { registrationId, access: value.access },
      }
    : { status: "unavailable" };
}

export async function readChatGptCredential(
  path: string,
  provider: OpenAIProviderId,
): Promise<CredentialRead> {
  try {
    const data: unknown = JSON.parse(
      (await readFile(path, "utf8")).replace(/^\uFEFF/, ""),
    );
    if (Check(authSchema, data)) {
      return classifyCredential(data[provider], provider);
    }
  } catch (error) {
    if (error instanceof Error && "code" in error && error.code === "ENOENT") {
      return { status: "absent" };
    }
  }
  return { status: "unavailable" };
}
