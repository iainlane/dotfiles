import { StatusCodes } from "http-status-codes";
import {
  BridgeWorkspaceQuarantinedError,
  ExecutionManifestError,
  type BridgeAssignment,
} from "@dotfiles/librechat-code-bridge";
import { beforeEach, expect, it } from "vitest";
import {
  ConversationRuntimeSupervisor,
  BridgeBodyDigestError,
  BridgeManifestError,
  BridgeOwnerError,
  BridgeRunnerError,
  superviseBridge,
  type ManifestClaims,
} from "#runtime/codeapi/bridge";
import {
  CODE_TENANT_ID,
  executionManifestPrincipal,
} from "#runtime/platform/identity";
import type { SessionLease } from "#runtime/sessions/sessions";

const userId = "0123456789abcdef01234567";

const runtimeId = `rt_${"a".repeat(40)}`;

const assignment: BridgeAssignment = {
  protocolVersion: 1,
  assignmentId: "assignment",
  workerId: "worker",
  incarnationId: "incarnation",
  generation: 1,
  leaseToken: "lease",
  expiresAt: "2026-11-08T12:00:00Z",
  runtimeSessionId: runtimeId,
  request: { headers: {}, body: { execution_manifest: "signed" } },
};

it("matches the opaque principal observed from the CodeAPI egress gateway", () => {
  expect(executionManifestPrincipal("6ade25fca20f1f42b68ec461")).toStrictEqual({
    user_id: "user:4PYroFHxlNaMqJf1v3d94ZRjg2iMV_NE",
    tenant_id: "tenant:xYa3je6WUsA_Ok13BhOZFL2TCETN7H2V",
  });
});

class FixtureRuntimes {
  readonly vms = new Set<string>();
  readonly leases = new Set<SessionLease>();
  readonly quarantined: { id: string; reason: string; bootId: string }[] = [];

  quarantineFailure: Error | undefined;
  respond: ((request: Request) => Promise<Response>) | undefined;
  whileStarting: () => void = () => {};
  whenReady: () => void = () => {};

  async acquireCodeRuntime(
    id: string,
    signal?: AbortSignal,
  ): Promise<SessionLease> {
    this.whileStarting();
    signal?.throwIfAborted();
    this.vms.add(id);
    this.whenReady();

    const lease: SessionLease = {
      session: {
        runtimeId: id,
        userId,
        conversationId: null,
        generation: 1,
        lastUsed: 0,
        checkpoint: false,
        expired: false,
        resetReason: "",
        quarantine: null,
      },
      guest: { socket: `/private/${id}`, bootId: "boot" },
      release: async () => {
        this.leases.delete(lease);
      },
    };

    this.leases.add(lease);

    return lease;
  }

  async reset(id: string): Promise<void> {
    this.vms.delete(id);
  }

  async quarantine(id: string, reason: string, bootId: string): Promise<void> {
    if (this.quarantineFailure !== undefined) {
      throw this.quarantineFailure;
    }

    this.quarantined.push({ id, reason, bootId });
    this.vms.delete(id);
  }

  async fetch(socket: string, request: Request): Promise<Response> {
    const vm = [...this.vms].find((id) => socket === `/private/${id}`);

    if (vm === undefined) {
      return new Response(null, { status: StatusCodes.BAD_GATEWAY });
    }

    if (this.respond !== undefined) {
      return await this.respond(request);
    }

    return Response.json({
      vm,
      method: request.method,
      path: new URL(request.url).pathname,
      headers: Object.fromEntries(request.headers),
      body: await request.text(),
    });
  }

  state() {
    return {
      vms: [...this.vms],
      leases: [...this.leases].map((lease) => lease.session.runtimeId),
    };
  }
}

let claims: ManifestClaims;

const manifestError = new ExecutionManifestError(
  "invalid_signature",
  'The fixture verifier accepts only the manifest "signed"',
);

let runtimes: FixtureRuntimes;

let reported: unknown[];

let supervisor: ConversationRuntimeSupervisor;

beforeEach(() => {
  claims = {
    user_id: "user:iGX-qO22lxaawrT15jOeFkOTgQM2QO60",
    tenant_id: "tenant:xYa3je6WUsA_Ok13BhOZFL2TCETN7H2V",
    execute_body_sha256: "body-digest",
  };

  runtimes = new FixtureRuntimes();

  reported = [];

  supervisor = new ConversationRuntimeSupervisor({
    userId,
    sessions: runtimes,
    fetch: async (socket, request) => await runtimes.fetch(socket, request),
    verifyManifest: (token) => {
      if (token !== "signed") {
        throw manifestError;
      }

      return claims;
    },
    bodyDigest: () => "body-digest",
    onError: (error) => {
      reported.push(error);
    },
  });
});

it("uses the verified runtime lease and omits host credentials", async () => {
  const lease = await supervisor.acquire(assignment);

  const response = await lease.execute({
    body: "{}",
    headers: {
      Authorization: "host-secret",
      "X-Runtime-Session-Id": "untrusted",
    },
  });

  const leased = runtimes.state().leases;

  await lease.release();

  const body: unknown = JSON.parse(response.body);

  expect({
    status: response.status,
    body,
    leased,
    runtimes: runtimes.state(),
  }).toStrictEqual({
    status: StatusCodes.OK,
    body: {
      vm: runtimeId,
      method: "POST",
      path: "/runner/api/v2/execute",
      headers: {
        "content-type": "application/json",
        "x-runtime-session-id": runtimeId,
      },
      body: "{}",
    },
    leased: [runtimeId],
    runtimes: { vms: [runtimeId], leases: [] },
  });
});

it.each([
  { user_id: "another-user" },
  { tenant_id: "another-tenant" },
  { user_id: userId },
  { tenant_id: CODE_TENANT_ID },
])(
  "rejects a different signed principal before creating a VM: %j",
  async (override) => {
    claims = { ...claims, ...override };

    await expect(supervisor.acquire(assignment)).rejects.toStrictEqual(
      new BridgeOwnerError(),
    );

    expect(runtimes.state()).toStrictEqual({ vms: [], leases: [] });
  },
);

it("rejects a manifest that fails verification before creating a VM", async () => {
  await expect(
    supervisor.acquire({
      ...assignment,
      request: { headers: {}, body: { execution_manifest: "tampered" } },
    }),
  ).rejects.toStrictEqual(new BridgeManifestError(manifestError));

  expect(runtimes.state()).toStrictEqual({ vms: [], leases: [] });
});

it("rejects a body digest mismatch before creating a VM", async () => {
  claims.execute_body_sha256 = "different";

  await expect(supervisor.acquire(assignment)).rejects.toStrictEqual(
    new BridgeBodyDigestError(),
  );

  expect(runtimes.state()).toStrictEqual({ vms: [], leases: [] });
});

it.each([
  { timing: "before acquisition", vms: [] },
  { timing: "while the VM starts", vms: [] },
  { timing: "after the VM is ready", vms: [runtimeId] },
])(
  "rejects cancellation $timing without leaking a lease",
  async ({ timing, vms }) => {
    const controller = new AbortController();

    const cancel = () => {
      controller.abort(new DOMException("Assignment cancelled", "AbortError"));
    };

    if (timing === "before acquisition") {
      cancel();
    }

    if (timing === "while the VM starts") {
      runtimes.whileStarting = cancel;
    }

    if (timing === "after the VM is ready") {
      runtimes.whenReady = cancel;
    }

    await expect(
      supervisor.acquire(assignment, controller.signal),
    ).rejects.toStrictEqual(
      new DOMException("Assignment cancelled", "AbortError"),
    );

    expect(runtimes.state()).toStrictEqual({ vms, leases: [] });
  },
);

class ConnectionLostError extends Error {
  constructor() {
    super("The VM closed the connection");

    this.name = "ConnectionLostError";
  }
}

const cancelled = new DOMException("Assignment cancelled", "AbortError");

interface CommandFailure {
  failure: string;
  respond: () => Promise<Response>;
  cancel?: boolean;
  reason: string;
  cause: Error;
}

it.each<CommandFailure>([
  {
    failure: "the connection to the VM failed",
    respond: async () => {
      throw new ConnectionLostError();
    },
    reason: "the connection to the VM was lost during a command",
    cause: new ConnectionLostError(),
  },
  {
    failure: "the command was cancelled",
    respond: async () => {
      throw cancelled;
    },
    cancel: true,
    reason: "a command was cancelled before it finished",
    cause: cancelled,
  },
  {
    failure: "the command was cancelled as it finished",
    respond: async () => Response.json({}),
    cancel: true,
    reason: "a command was cancelled before it finished",
    cause: cancelled,
  },
  ...[
    { status: StatusCodes.INTERNAL_SERVER_ERROR, error: "runner failed" },
    { status: StatusCodes.TOO_MANY_REQUESTS, error: "runner busy" },
    { status: StatusCodes.CONFLICT, error: "session_workspace_dirty" },
  ].map(({ status, error }) => ({
    failure: `the runner returned ${status} ${error}`,
    respond: async () => Response.json({ error }, { status }),
    reason: `the command runner returned HTTP ${status}`,
    cause: new BridgeRunnerError(status, error),
  })),
])(
  "quarantines only the conversation's VM when $failure",
  async ({ respond, cancel = false, reason, cause }) => {
    runtimes.respond = respond;
    const controller = new AbortController();
    const lease = await supervisor.acquire(assignment);

    if (cancel) {
      controller.abort(cancelled);
    }

    const response = await lease.execute({
      body: "{}",
      headers: {},
      signal: controller.signal,
    });

    await lease.release();

    expect({
      status: response.status,
      body: JSON.parse(response.body) as unknown,
      quarantined: runtimes.quarantined,
      reported,
      state: runtimes.state(),
    }).toStrictEqual({
      status: StatusCodes.FAILED_DEPENDENCY,
      body: {
        error: `The command may have completed only partly: ${reason}. The next operation restarts the VM from its existing disk.`,
      },
      quarantined: [{ id: runtimeId, reason, bootId: "boot" }],
      reported: [cause],
      state: { vms: [], leases: [] },
    });
  },
);

it("reports a failed quarantine after releasing the lease", async () => {
  runtimes.quarantineFailure = new ConnectionLostError();
  runtimes.respond = async () =>
    new Response(null, { status: StatusCodes.INTERNAL_SERVER_ERROR });
  const lease = await supervisor.acquire(assignment);
  await lease.execute({ body: "{}", headers: {} });

  await expect(lease.release()).rejects.toBe(runtimes.quarantineFailure);

  expect(runtimes.state()).toStrictEqual({ vms: [runtimeId], leases: [] });
});

it("keeps the VM running when the runner rejects a command", async () => {
  const rejection = { message: "Unsupported language" };
  runtimes.respond = async () =>
    Response.json(rejection, { status: StatusCodes.BAD_REQUEST });
  const lease = await supervisor.acquire(assignment);

  const response = await lease.execute({ body: "{}", headers: {} });

  await lease.release();

  expect({
    status: response.status,
    body: JSON.parse(response.body) as unknown,
    state: runtimes.state(),
  }).toStrictEqual({
    status: StatusCodes.BAD_REQUEST,
    body: rejection,
    state: { vms: [runtimeId], leases: [] },
  });
});

it("replaces a worker that stopped after quarantining a workspace", async () => {
  const quarantine = new BridgeWorkspaceQuarantinedError("ambiguous result");
  const fatal = new ConnectionLostError();
  const failures: Error[] = [quarantine, fatal];

  await expect(
    superviseBridge(
      () => ({
        run: async () => {
          throw failures.shift() ?? new Error("Unexpected worker");
        },
      }),
      new AbortController().signal,
      (error) => {
        reported.push(error);
      },
    ),
  ).rejects.toBe(fatal);

  expect({ reported, failures }).toStrictEqual({
    reported: [quarantine],
    failures: [],
  });
});
