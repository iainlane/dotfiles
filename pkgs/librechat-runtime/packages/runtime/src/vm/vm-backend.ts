import { z } from "zod";
import {
  WorkspaceRecoveryError,
  WorkspaceStartupCleanupError,
} from "#runtime/platform/errors";
import {
  resumeVm,
  saveVmSnapshot,
  VmMonitorUnavailableError,
} from "#runtime/vm/vm-monitor";
import type { SocketFetch } from "#runtime/http/http-socket";
import {
  qemuArguments,
  type VmBootSpecification,
  type VmRuntime,
} from "#runtime/vm/qemu";
import type {
  ManagedProcess,
  ProcessRunner,
} from "#runtime/platform/processes";
import type { Guest, GuestBackend, Session } from "#runtime/sessions/sessions";

const controlTimeouts = {
  bind: 120_000,
  resume: 480_000,
  quiesce: 150_000,
  shutdown: 10_000,
};

const powerOffTimeout = 15_000;

export class VmStartupCleanupError extends WorkspaceStartupCleanupError {
  override readonly name = "VmStartupCleanupError";
}

export interface VmFiles {
  prepare(
    session: Session,
    restore?: boolean,
  ): Promise<
    Pick<
      VmBootSpecification,
      "disk" | "kernel" | "initrd" | "init" | "controlSocket" | "monitorSocket"
    > & { runtime: VmRuntime; snapshot?: "librechat" }
  >;

  readCheckpoint(session: Session): Promise<ReadableStream<Uint8Array>>;

  saveCheckpoint(
    session: Session,
    body: ReadableStream<Uint8Array>,
  ): Promise<void>;

  saveSnapshot(session: Session, disk: string): Promise<void>;

  remove(session: Session): Promise<void>;
}

interface VmBackendOptions {
  boot: Pick<
    VmBootSpecification,
    "ironPort" | "fileRelayPort" | "archiveBrokerPort"
  >;
  files: VmFiles;
  processes: ProcessRunner;
  fetch: SocketFetch;

  delay(milliseconds: number, signal?: AbortSignal): Promise<void>;

  timeout(milliseconds: number): AbortSignal;

  newBootId(): string;
  now(): number;
  caCertificate: string;
  archiveToken: string;
  executionPublicKey: string;

  onFailure(session: Session, guest: Guest, error: unknown): Promise<void>;

  onError(error: unknown): void;

  resumeVm?: typeof resumeVm;
  saveVmSnapshot?: typeof saveVmSnapshot;
}

export class VmBootError extends Error {
  constructor() {
    super(
      "The conversation VM did not become ready before its startup deadline",
    );

    this.name = "VmBootError";
  }
}

export class VmBindingError extends Error {
  constructor() {
    super("The conversation VM rejected its runtime binding");

    this.name = "VmBindingError";
  }
}

export class VmRestoreError extends Error {
  constructor() {
    super("The conversation workspace checkpoint could not be restored");

    this.name = "VmRestoreError";
  }
}

export class VmMcpStartupError extends Error {
  constructor() {
    super("The conversation MCP servers could not be started");

    this.name = "VmMcpStartupError";
  }
}

export class VmQuiesceError extends Error {
  constructor() {
    super(
      "The conversation MCP processes could not be stopped for checkpointing",
    );

    this.name = "VmQuiesceError";
  }
}

export class VmCheckpointError extends Error {
  constructor() {
    super("The conversation runner did not produce a complete checkpoint");

    this.name = "VmCheckpointError";
  }
}

export class VmProcessMissingError extends Error {
  constructor() {
    super("The controller has no managed process for this VM boot");

    this.name = "VmProcessMissingError";
  }
}

export class QemuBackend implements GuestBackend {
  private readonly options: VmBackendOptions;
  private readonly processes = new Map<string, ManagedProcess>();
  private readonly snapshotCapable = new Set<string>();
  private readonly poweringOff = new Set<string>();
  private readonly boots = new Map<
    string,
    Awaited<ReturnType<VmFiles["prepare"]>>
  >();

  constructor(options: VmBackendOptions) {
    this.options = options;
  }

  private async ready(
    socket: string,
    process: ManagedProcess,
    signal: AbortSignal,
    remaining = 120,
  ): Promise<boolean> {
    signal.throwIfAborted();

    if (!process.running() || remaining === 0) {
      throw new VmBootError();
    }

    let response: Response | null;

    try {
      response = await this.options.fetch(
        socket,
        new Request("http://guest/health", {
          signal: AbortSignal.any([signal, this.options.timeout(1000)]),
        }),
      );
    } catch {
      signal.throwIfAborted();

      response = null;
    }

    if (response !== null) {
      signal.throwIfAborted();

      if (response.ok) {
        return z
          .object({ resumeClock: z.boolean().default(false) })
          .parse(await response.json()).resumeClock;
      }
      await response.body?.cancel();
    }

    await this.options.delay(1000, signal);

    return await this.ready(socket, process, signal, remaining - 1);
  }

  private async resume(
    socket: string,
    process: ManagedProcess,
    signal: AbortSignal,
    remaining = 120,
  ): Promise<void> {
    signal.throwIfAborted();
    if (!process.running() || remaining === 0) {
      throw new VmBootError();
    }
    try {
      await (this.options.resumeVm ?? resumeVm)(socket, undefined, signal);
      return;
    } catch (error) {
      signal.throwIfAborted();
      if (!(error instanceof VmMonitorUnavailableError)) {
        throw error;
      }
    }
    await this.options.delay(1000, signal);
    await this.resume(socket, process, signal, remaining - 1);
  }

  private async control(
    guest: Guest,
    path: keyof typeof controlTimeouts,
    payload: unknown = {},
    signal?: AbortSignal,
  ): Promise<Response> {
    const deadline = this.options.timeout(controlTimeouts[path]);

    return await this.options.fetch(
      guest.socket,
      new Request(`http://guest/control/${path}`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          ...(path === "resume"
            ? { "x-librechat-resume-time": String(this.options.now()) }
            : {}),
        },
        body: JSON.stringify(payload),
        signal:
          signal === undefined ? deadline : AbortSignal.any([signal, deadline]),
      }),
    );
  }

  async start(
    session: Session,
    restore: boolean,
    signal?: AbortSignal,
  ): Promise<Guest> {
    const startupSignal = signal ?? new AbortController().signal;

    startupSignal.throwIfAborted();

    const paths = await this.options.files.prepare(session, restore);

    startupSignal.throwIfAborted();

    const process = await this.options.processes.start({
      executable: paths.runtime.executable,
      args: qemuArguments({ ...this.options.boot, ...paths.runtime, ...paths }),
    });

    const guest: Guest = {
      socket: paths.controlSocket,
      bootId: this.options.newBootId(),
    };

    this.processes.set(guest.bootId, process);
    this.boots.set(guest.bootId, paths);

    try {
      startupSignal.throwIfAborted();

      if (paths.snapshot !== undefined) {
        await this.resume(paths.monitorSocket, process, startupSignal);
      }

      const resumeClock = await this.ready(
        guest.socket,
        process,
        startupSignal,
      );
      if (resumeClock) {
        this.snapshotCapable.add(guest.bootId);
      }
      if (paths.snapshot !== undefined && !resumeClock) {
        throw new VmRestoreError();
      }

      const binding = await this.control(
        guest,
        "bind",
        {
          runtimeId: session.runtimeId,
          caCertificate: this.options.caCertificate,
          archiveToken: this.options.archiveToken,
          executionPublicKey: this.options.executionPublicKey,
        },
        startupSignal,
      );

      await binding.body?.cancel();

      startupSignal.throwIfAborted();

      if (!binding.ok) {
        throw new VmBindingError();
      }

      if (restore && paths.snapshot === undefined) {
        const body = await this.options.files.readCheckpoint(session);

        const init: RequestInit & { duplex: "half" } = {
          method: "POST",
          body,
          duplex: "half",
          headers: { "x-runtime-session-id": session.runtimeId },
          signal: AbortSignal.any([
            startupSignal,
            this.options.timeout(120_000),
          ]),
        };

        const restored = await this.options.fetch(
          guest.socket,
          new Request("http://guest/runner/api/v2/session/restore", init),
        );

        await restored.body?.cancel();

        startupSignal.throwIfAborted();

        if (!restored.ok) {
          throw new VmRestoreError();
        }
      }

      const mcp = await this.control(guest, "resume", {}, startupSignal);

      await mcp.body?.cancel();

      startupSignal.throwIfAborted();

      if (!mcp.ok) {
        throw new VmMcpStartupError();
      }

      void this.watchProcess(session, guest, process);

      return guest;
    } catch (error) {
      try {
        await process.stop();
      } catch (cleanup) {
        throw new VmStartupCleanupError(guest, error, cleanup);
      }

      this.processes.delete(guest.bootId);
      this.boots.delete(guest.bootId);
      this.snapshotCapable.delete(guest.bootId);

      startupSignal.throwIfAborted();

      throw error;
    }
  }

  private async watchProcess(
    session: Session,
    guest: Guest,
    process: ManagedProcess,
  ): Promise<void> {
    try {
      await process.exited;
    } catch (error) {
      if (this.poweringOff.has(guest.bootId)) {
        return;
      }

      try {
        await this.options.onFailure(session, guest, error);
      } catch (failure) {
        this.options.onError(failure);
      }
    } finally {
      this.poweringOff.delete(guest.bootId);
    }
  }

  async checkpoint(session: Session, guest: Guest): Promise<void> {
    const paths = this.boots.get(guest.bootId);

    if (paths === undefined) {
      throw new VmProcessMissingError();
    }

    if (!this.snapshotCapable.has(guest.bootId)) {
      await this.checkpointWorkspace(session, guest);
      return;
    }

    await (this.options.saveVmSnapshot ?? saveVmSnapshot)(
      paths.monitorSocket,
      async () => {
        await this.options.files.saveSnapshot(session, paths.disk);
      },
    );
  }

  private async checkpointWorkspace(
    session: Session,
    guest: Guest,
  ): Promise<void> {
    try {
      const quiesced = await this.control(guest, "quiesce");

      await quiesced.body?.cancel();

      if (!quiesced.ok) {
        throw new VmQuiesceError();
      }

      const response = await this.options.fetch(
        guest.socket,
        new Request("http://guest/runner/api/v2/session/checkpoint", {
          headers: { "x-runtime-session-id": session.runtimeId },
          signal: this.options.timeout(120_000),
        }),
      );

      if (!response.ok || response.body === null) {
        await response.body?.cancel();

        throw new VmCheckpointError();
      }

      await this.options.files.saveCheckpoint(session, response.body);
    } catch (error) {
      let resumed: Response;

      try {
        resumed = await this.control(guest, "resume");

        await resumed.body?.cancel();
      } catch (cause) {
        throw new WorkspaceRecoveryError({ cause });
      }

      if (!resumed.ok) {
        throw new WorkspaceRecoveryError();
      }

      throw error;
    }
  }

  /**
   * Powers off the guest so that it writes its cached data to disk. A guest
   * that does not power off in time is stopped as by {@link stop}.
   */
  async shutdown(session: Session, guest: Guest): Promise<void> {
    const process = this.processes.get(guest.bootId);

    if (process === undefined) {
      throw new VmProcessMissingError();
    }

    if (process.running()) {
      this.poweringOff.add(guest.bootId);
      await this.powerOff(guest, process);
    }

    await this.stop(session, guest);
  }

  private async powerOff(guest: Guest, process: ManagedProcess): Promise<void> {
    try {
      const response = await this.control(guest, "shutdown");
      await response.body?.cancel();

      if (!response.ok) {
        return;
      }
    } catch {
      return;
    }

    const deadline = new AbortController();

    await Promise.allSettled([
      Promise.race([
        process.exited,
        this.options.delay(powerOffTimeout, deadline.signal),
      ]),
    ]);
    deadline.abort();
  }

  async stop(_session: Session, guest: Guest): Promise<void> {
    const process = this.processes.get(guest.bootId);

    if (process === undefined) {
      throw new VmProcessMissingError();
    }

    await process.stop();

    this.processes.delete(guest.bootId);
    this.boots.delete(guest.bootId);
    this.snapshotCapable.delete(guest.bootId);
  }

  async remove(session: Session): Promise<void> {
    await this.options.files.remove(session);
  }
}
