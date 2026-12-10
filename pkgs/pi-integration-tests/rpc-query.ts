import assert from "node:assert/strict";
import { Type } from "typebox";
import { Check } from "typebox/value";
import { withPiRpc } from "./rpc-session.js";

const [pi, requestsJson, ...args] = process.argv.slice(2);
assert.ok(
  pi !== undefined && pi !== "" && requestsJson !== undefined,
  "Pass Pi, a JSON array of RPC requests and Pi's arguments",
);
const requests: unknown = JSON.parse(requestsJson);
assert.ok(
  Check(Type.Array(Type.Record(Type.String(), Type.Unknown())), requests),
  "Expected the RPC requests to be a JSON array of objects",
);

await withPiRpc(pi, args, async (session) => {
  for (const request of requests) {
    // eslint-disable-next-line no-await-in-loop -- Pi answers requests in order.
    await session.request(request);
  }
});
