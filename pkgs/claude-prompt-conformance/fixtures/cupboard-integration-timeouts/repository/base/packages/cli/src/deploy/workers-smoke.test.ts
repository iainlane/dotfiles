import { Miniflare } from "miniflare";
import { setTimeout as delay } from "node:timers/promises";
import { afterAll, beforeAll, expect, it } from "vitest";

let workers: Miniflare;

beforeAll(() => {
  workers = new Miniflare({
    compatibilityDate: "2026-06-01",
    workers: [
      {
        name: "gateway",
        modules: true,
        scriptPath: "packages/cli/src/deploy/gateway.mjs",
        serviceBindings: { COUNTER_SERVICE: "counter" },
      },
      {
        name: "counter",
        modules: true,
        scriptPath: "packages/cli/src/deploy/counter.mjs",
        durableObjects: { COUNTERS: "Counter" },
      },
    ],
  });
}, 30_000);

afterAll(async () => {
  await workers.dispose();
});

it("dispatches to the second Worker and its Durable Object", async () => {
  await delay(Number(process.env.CUPBOARD_FIXTURE_STARTUP_DELAY_MS ?? 0));
  const response = await workers.dispatchFetch("http://fixture.test/count");

  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ count: 1 });
});
