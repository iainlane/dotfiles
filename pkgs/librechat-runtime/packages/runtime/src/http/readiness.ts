export interface HttpProbeOptions {
  fetch?: typeof globalThis.fetch;
  timeoutMs?: number;
}

export async function httpReady(
  url: string,
  options: HttpProbeOptions = {},
): Promise<boolean> {
  try {
    const response = await (options.fetch ?? globalThis.fetch)(url, {
      signal: AbortSignal.timeout(options.timeoutMs ?? 500),
    });

    await response.body?.cancel();

    return response.ok;
  } catch {
    return false;
  }
}
