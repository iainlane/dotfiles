import { randomBytes } from "node:crypto";
import { mkdir, open, readFile, rename, rm } from "node:fs/promises";
import { dirname } from "node:path";
import {
  CredentialReadError,
  CredentialFormatError,
  type CredentialLabel,
} from "#runtime/platform/errors";

export type CredentialReader = (
  file: string,
  label: CredentialLabel,
) => Promise<string>;

export async function readCredential(
  file: string,
  label: CredentialLabel,
): Promise<string> {
  let value: string;

  try {
    value = (await readFile(file, "utf8")).trim();
  } catch (cause) {
    throw new CredentialReadError({ file, label }, cause);
  }

  if (!value || /[\r\n\0]/u.test(value)) {
    throw new CredentialFormatError({ file, label });
  }

  return value;
}

export async function syncParent(file: string): Promise<void> {
  const directory = await open(dirname(file), "r");

  try {
    await directory.sync();
  } finally {
    await directory.close();
  }
}

export async function writePrivateFile(
  file: string,
  contents: string | Uint8Array,
): Promise<void> {
  await mkdir(dirname(file), { recursive: true, mode: 0o700 });

  const temporary = `${file}.${randomBytes(12).toString("hex")}.tmp`;

  try {
    const handle = await open(temporary, "wx", 0o600);

    try {
      await handle.writeFile(contents);

      await handle.sync();
    } finally {
      await handle.close();
    }

    await rename(temporary, file);

    await syncParent(file);
  } finally {
    await rm(temporary, { force: true });
  }
}

export async function writePrivateJson(
  file: string,
  value: unknown,
): Promise<void> {
  await writePrivateFile(file, `${JSON.stringify(value, null, 2)}\n`);
}
