import { spawn, type IPty } from "@homebridge/node-pty-prebuilt-multiarch";
import { setTimeout as delay } from "node:timers/promises";
import { onTestFinished } from "vitest";
import xterm from "@xterm/headless";
import { visibleWidth } from "@earendil-works/pi-tui";
import { ProcessGroup } from "./process-group.ts";

interface Configuration {
  command: string[];
  cwd: string;
  env: Record<string, string>;
  columns: number;
  rows: number;
}

export class MissingPtyCommandError extends Error {
  constructor() {
    super("Expected a PTY command");
    this.name = "MissingPtyCommandError";
  }
}

export class PtyExitedError extends Error {
  readonly code: number;
  readonly output: string;

  constructor(code: number, output: string, options?: { cause: unknown }) {
    super(`PTY process exited with ${code}:\n${output.slice(-12000)}`, options);
    this.code = code;
    this.output = output;
    this.name = "PtyExitedError";
  }
}

export class TerminalReadError extends Error {
  constructor(options: { cause: unknown }) {
    super("Cannot read the terminal screen", options);
    this.name = "TerminalReadError";
  }
}

/** The terminal closed while a check was still failing. */
export class TerminalClosedError extends Error {
  constructor(options: { cause: unknown }) {
    super("The terminal closed before the check passed", options);
    this.name = "TerminalClosedError";
  }
}

export class PiTerminal {
  readonly terminal = new xterm.Terminal({
    cols: 220,
    rows: 24,
    allowProposedApi: true,
  });
  private readonly process: IPty;
  private readonly group: ProcessGroup;
  private stopping: Promise<void> | undefined;
  private readonly closed = Promise.withResolvers<void>();
  private writes = Promise.resolve();
  private closing = false;
  private output = "";
  private code: number | undefined;
  private readonly changes = new Set<() => void>();
  private readonly waits = new Set<() => void>();

  constructor(configuration: Configuration) {
    const [file, ...args] = configuration.command;
    if (file === undefined) {
      throw new MissingPtyCommandError();
    }
    try {
      this.process = spawn(file, args, {
        name: "xterm-256color",
        cwd: configuration.cwd,
        env: configuration.env,
        cols: configuration.columns,
        rows: configuration.rows,
      });
    } catch (error) {
      this.terminal.dispose();
      throw error;
    }
    this.group = new ProcessGroup(this.process.pid);
    this.process.onExit(({ exitCode }) => {
      this.code = exitCode;
      this.closed.resolve();
      this.notify();
    });
    this.terminal.onData((data) => this.input(data));
    this.process.onData((data) => {
      this.output += data;
      this.writes = this.write(this.writes, data);
    });
    onTestFinished(async ({ task }) => {
      if (task.result?.state === "fail") {
        console.error(await this.report());
      }
      await this.close();
    });
  }

  private async write(previous: Promise<void>, data: string): Promise<void> {
    await previous;
    await new Promise<void>((resolve) => {
      this.terminal.write(data, () => {
        resolve();
        this.notify();
      });
    });
  }

  private async report(): Promise<string> {
    let screen: string[];
    try {
      screen = await this.screen();
    } catch {
      screen = [];
    }
    return `${screen.join("\n")}\n${this.diagnostics()}`;
  }

  private notify(): void {
    for (const change of this.changes) {
      change();
    }
  }

  /**
   * Resolves once `check` passes. `check` runs against the screen now and
   * after each write of Pi's output to the terminal. With `poll`, it also runs
   * every 10 ms, for a check that reads files written by Pi. Pi can write a
   * file without writing to the terminal, and fs.watch uses FSEvents on
   * macOS, which can deliver a change late or not at all.
   *
   * When the PTY process exits or the terminal closes first, the wait rejects
   * with PtyExitedError or TerminalClosedError, and the error's cause is the
   * last failure of `check`.
   */
  until(
    check: (screen: string[]) => void | Promise<void>,
    { poll = false }: { poll?: boolean } = {},
  ): Promise<void> {
    return new Promise((resolve, reject) => {
      let done = false;
      let running = false;
      let again = false;
      let lastFailure: unknown;
      const timer = poll ? setInterval(() => schedule(), 10) : undefined;
      const finish = (error: Error | undefined) => {
        if (done) {
          return;
        }

        done = true;
        this.changes.delete(schedule);
        this.waits.delete(cancel);
        clearInterval(timer);
        if (error === undefined) {
          resolve();
        } else {
          reject(error);
        }
      };
      const attempt = async () => {
        let screen: string[];
        try {
          screen = await this.screen();
        } catch (error) {
          finish(
            error instanceof PtyExitedError
              ? new PtyExitedError(error.code, error.output, {
                  cause: lastFailure,
                })
              : new TerminalReadError({ cause: error }),
          );
          return;
        }
        try {
          await check(screen);
          finish(undefined);
        } catch (error) {
          lastFailure = error;
        }
      };
      const run = async () => {
        try {
          await attempt();
        } catch {
          // The wait has already settled when `attempt` rejects.
        }
        running = false;
        if (again) {
          again = false;
          schedule();
        }
      };
      const schedule = (): void => {
        if (done) {
          return;
        }
        if (running) {
          again = true;
          return;
        }
        running = true;
        void run();
      };
      const cancel = () =>
        finish(new TerminalClosedError({ cause: lastFailure }));
      this.changes.add(schedule);
      this.waits.add(cancel);
      if (this.closing) {
        cancel();
        return;
      }
      schedule();
    });
  }

  /**
   * Waits until `ready` passes and `read` has returned the same value for
   * `quietMs` milliseconds, then returns that value. Rows that settle over
   * several renders can then be compared once, so a wrong expectation fails
   * with a diff instead of a timeout.
   */
  async settled<T>(
    read: (screen: string[]) => T,
    ready: (screen: string[]) => void = () => {},
    quietMs = 750,
  ): Promise<T> {
    let last: string | undefined;
    let since = 0;

    for (;;) {
      // eslint-disable-next-line no-await-in-loop -- Each reading waits for the screen to be ready again.
      await this.until(ready);
      // eslint-disable-next-line no-await-in-loop -- The value must come from the latest screen.
      const value = read(await this.screen());
      const key = JSON.stringify(value);

      if (key !== last) {
        last = key;
        since = Date.now();
      } else if (Date.now() - since >= quietMs) {
        return value;
      }

      // eslint-disable-next-line no-await-in-loop -- Polls the screen while it is quiet.
      await delay(50);
    }
  }

  input(value: string): void {
    if (this.code === undefined && !this.closing) {
      this.process.write(value);
    }
  }

  resize(columns: number, rows = 24): void {
    this.terminal.resize(columns, rows);
    if (this.code === undefined && !this.closing) {
      this.process.resize(columns, rows);
    }
  }

  async screen(): Promise<string[]> {
    await this.writes;

    if (this.code !== undefined && !this.closing) {
      throw new PtyExitedError(this.code, this.output);
    }

    const buffer = this.terminal.buffer.active;

    return Array.from(
      { length: this.terminal.rows },
      (_, row) =>
        buffer.getLine(buffer.viewportY + row)?.translateToString(true) ?? "",
    );
  }

  diagnostics(): string {
    return this.output.slice(-12000);
  }

  color(value?: string): number | undefined {
    return this.style(value)?.color;
  }

  style(value?: string): { color: number; bold: boolean } | undefined {
    const buffer = this.terminal.buffer.active;
    const last = buffer.viewportY + this.terminal.rows - 1;

    for (let row = last; row >= buffer.viewportY; row--) {
      const line = buffer.getLine(row);

      if (!line) {
        continue;
      }

      const text = line.translateToString(true);
      const index = value === undefined ? 0 : text.indexOf(value);

      if (index < 0) {
        continue;
      }

      const cell = line.getCell(visibleWidth(text.slice(0, index)));

      if (!cell) {
        return undefined;
      }

      return { color: cell.getFgColor(), bold: Boolean(cell.isBold()) };
    }

    return undefined;
  }

  close(): Promise<void> {
    this.closing = true;
    for (const cancel of this.waits) {
      cancel();
    }
    this.stopping ??= this.stop();
    return this.stopping;
  }

  private async stop(): Promise<void> {
    try {
      await this.group.close();
      await this.closed.promise;
      await this.writes;
    } finally {
      this.terminal.dispose();
    }
  }
}
