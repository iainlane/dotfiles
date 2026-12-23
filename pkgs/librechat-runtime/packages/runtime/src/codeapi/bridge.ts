import { StatusCodes } from "http-status-codes";
import { z } from "zod";
import { QuarantineTargetError } from "#runtime/platform/errors";
import { executionManifestPrincipal } from "#runtime/platform/identity";
import {
  BridgeWorkspaceQuarantinedError,
  type BridgeAssignment,
  type BridgeWorker,
  type ExecutionManifestClaims,
  type RuntimeExecutionRequest,
  type RuntimeLease,
  type RuntimeSupervisor,
} from "@dotfiles/librechat-code-bridge";
import type { Guest, SessionLease } from "#runtime/sessions/sessions";
import type { SocketFetch } from "#runtime/http/http-socket";

interface SessionAccess {
  acquireCodeRuntime(
    runtimeId: string,
    signal?: AbortSignal,
  ): Promise<SessionLease>;

  reset(runtimeId: string): Promise<void>;

  quarantine(runtimeId: string, reason: string, bootId: string): Promise<void>;
}

export type ManifestClaims = Pick<
  ExecutionManifestClaims,
  "user_id" | "tenant_id" | "execute_body_sha256"
>;

type ConversationLease = Required<Pick<RuntimeLease, "execute" | "release">> &
  Pick<RuntimeLease, "sessionId">;

interface BridgeOptions {
  userId: string;
  sessions: SessionAccess;
  fetch: SocketFetch;

  verifyManifest(token: string): ManifestClaims;

  bodyDigest(body: unknown): string;

  onError(error: unknown): void;
}

interface RunnerResponse {
  status: number;
  body: string;
}

export class BridgeAssignmentKindError extends Error {
  constructor() {
    super("This worker accepts only conversation-scoped code execution");

    this.name = "BridgeAssignmentKindError";
  }
}

export class BridgeRuntimeIdentityError extends Error {
  constructor() {
    super("The CodeAPI assignment requires a canonical runtime identity");

    this.name = "BridgeRuntimeIdentityError";
  }
}

export class BridgeManifestError extends Error {
  constructor(cause?: unknown) {
    super("The CodeAPI assignment has no valid signed execution manifest", {
      cause,
    });

    this.name = "BridgeManifestError";
  }
}

export class BridgeOwnerError extends Error {
  constructor() {
    super(
      "The signed CodeAPI assignment belongs to a different account or tenant",
    );

    this.name = "BridgeOwnerError";
  }
}

export class BridgeBodyDigestError extends Error {
  constructor() {
    super("The CodeAPI request body differs from its signed manifest");

    this.name = "BridgeBodyDigestError";
  }
}

export class BridgeRunnerError extends Error {
  readonly status: number;

  constructor(status: number, detail = "no error message") {
    super(`The command runner returned HTTP ${status}: ${detail}`);

    this.name = "BridgeRunnerError";
    this.status = status;
  }
}

const runnerErrorSchema = z.object({ error: z.string() });

function runnerError(body: string): string | undefined {
  try {
    return runnerErrorSchema.parse(JSON.parse(body)).error;
  } catch {
    return undefined;
  }
}

const retryableStatuses: ReadonlySet<number> = new Set([
  StatusCodes.REQUEST_TIMEOUT,
  StatusCodes.TOO_MANY_REQUESTS,
]);

/** Rejects a response that does not show whether the command changed files. */
function assertDefinite({ status, body }: RunnerResponse): void {
  if (status < 400) {
    return;
  }

  const error = runnerError(body);

  if (
    status >= 500 ||
    retryableStatuses.has(status) ||
    error === "session_workspace_dirty"
  ) {
    throw new BridgeRunnerError(status, error);
  }
}

function failureReason(error: unknown, signal?: AbortSignal): string {
  if (signal?.aborted === true) {
    return "a command was cancelled before it finished";
  }

  if (error instanceof BridgeRunnerError) {
    return `the command runner returned HTTP ${error.status}`;
  }

  return "the connection to the VM was lost during a command";
}

/**
 * Runs a bridge worker until `signal` aborts. A worker stops permanently after
 * it quarantines a workspace, so another worker replaces it. Any other failure
 * rejects.
 */
export async function superviseBridge(
  createWorker: () => Pick<BridgeWorker, "run">,
  signal: AbortSignal,
  onError: (error: unknown) => void,
): Promise<void> {
  try {
    await createWorker().run(signal);

    return;
  } catch (error) {
    if (!(error instanceof BridgeWorkspaceQuarantinedError)) {
      throw error;
    }

    onError(error);
  }

  if (!signal.aborted) {
    await superviseBridge(createWorker, signal, onError);
  }
}

const bodySchema = z.looseObject({ execution_manifest: z.string().min(1) });

export class ConversationRuntimeSupervisor implements RuntimeSupervisor {
  private readonly options: BridgeOptions;
  private readonly boots = new Map<string, string>();

  constructor(options: BridgeOptions) {
    this.options = options;
  }

  async acquire(
    assignment: BridgeAssignment,
    signal?: AbortSignal,
  ): Promise<ConversationLease> {
    signal?.throwIfAborted();

    if (
      assignment.executionKind !== undefined &&
      assignment.executionKind !== "sandbox"
    ) {
      throw new BridgeAssignmentKindError();
    }

    const runtimeId = assignment.runtimeSessionId;

    if (runtimeId === undefined || !/^rt_[a-f0-9]{40}$/u.test(runtimeId)) {
      throw new BridgeRuntimeIdentityError();
    }

    const body = bodySchema.safeParse(
      "body" in assignment.request ? assignment.request.body : null,
    );

    if (!body.success) {
      throw new BridgeManifestError();
    }

    let claims: ManifestClaims;

    try {
      claims = this.options.verifyManifest(body.data.execution_manifest);
    } catch (cause) {
      throw new BridgeManifestError(cause);
    }

    const principal = executionManifestPrincipal(this.options.userId);

    if (
      claims.user_id !== principal.user_id ||
      claims.tenant_id !== principal.tenant_id
    ) {
      throw new BridgeOwnerError();
    }

    if (claims.execute_body_sha256 !== this.options.bodyDigest(body.data)) {
      throw new BridgeBodyDigestError();
    }

    const lease = await this.options.sessions.acquireCodeRuntime(
      runtimeId,
      signal,
    );

    if (signal?.aborted === true) {
      await lease.release();

      signal.throwIfAborted();
    }

    this.boots.set(runtimeId, lease.guest.bootId);

    let recovery: Promise<PromiseSettledResult<void>[]> | undefined;

    return {
      sessionId: runtimeId,
      release: async () => {
        const results = await recovery;

        await lease.release();

        for (const result of results ?? []) {
          if (result.status === "rejected") {
            throw result.reason;
          }
        }
      },
      execute: async (request) => {
        try {
          return await this.execute(lease.guest, runtimeId, request);
        } catch (error) {
          this.options.onError(error);

          const reason = failureReason(error, request.signal);

          // Powering off the VM can take many seconds. The chat should receive
          // the error first, so `release` waits for the quarantine.
          recovery = Promise.allSettled([
            this.options.sessions.quarantine(
              runtimeId,
              reason,
              lease.guest.bootId,
            ),
          ]);

          // After a 5xx status, the worker stops without settling the
          // assignment, which blocks every other conversation until it expires.
          return {
            status: StatusCodes.FAILED_DEPENDENCY,
            body: JSON.stringify({
              error: `The command may have completed only partly: ${reason}. The next operation restarts the VM from its existing disk.`,
            }),
          };
        }
      },
    };
  }

  private async execute(
    guest: Guest,
    runtimeId: string,
    request: RuntimeExecutionRequest,
  ): Promise<RunnerResponse> {
    const headers = new Headers({
      "content-type": "application/json",
      "x-runtime-session-id": runtimeId,
    });

    for (const [name, value] of Object.entries(request.headers)) {
      if (
        ["x-codeapi-execution-manifest", "x-sandbox-egress-grant"].includes(
          name.toLowerCase(),
        )
      ) {
        headers.set(name, value);
      }
    }

    const response = await this.options.fetch(
      guest.socket,
      new Request(`http://guest/runner${request.path ?? "/api/v2/execute"}`, {
        method: "POST",
        headers,
        body: request.body,
        signal: request.signal,
      }),
    );

    const result = { status: response.status, body: await response.text() };

    request.signal?.throwIfAborted();

    assertDefinite(result);

    return result;
  }

  async reset(runtimeId: string): Promise<void> {
    await this.options.sessions.reset(runtimeId);
  }

  async quarantine(runtimeId: string, reason: string): Promise<void> {
    const bootId = this.boots.get(runtimeId);

    if (bootId === undefined) {
      throw new QuarantineTargetError();
    }

    await this.options.sessions.quarantine(runtimeId, reason, bootId);
  }
}
