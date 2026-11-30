import type {
  ExtensionUIContext,
  Theme,
} from "@earendil-works/pi-coding-agent";
import {
  Container,
  isFocusable,
  type Component,
  type Focusable,
  type TUI,
} from "@earendil-works/pi-tui";

import { DockGuard, type DockVisibility } from "./dock-guard.ts";

interface FocusTUI extends TUI {
  getFocusedComponent(): Component | null;
  isOverlayFocused?(): boolean;
}

export function supportsFocus(tui: TUI): tui is FocusTUI {
  return (
    "getFocusedComponent" in tui &&
    typeof tui.getFocusedComponent === "function"
  );
}

function containsComponent(root: Component, target: Component): boolean {
  return (
    root === target ||
    (root instanceof Container &&
      root.children.some((child) => containsComponent(child, target)))
  );
}

function overlayHasFocus(tui: FocusTUI): boolean {
  // The fullscreen renderer can mount the editor outside the children list.
  if (typeof tui.isOverlayFocused === "function") {
    return tui.isOverlayFocused();
  }

  const focused = tui.getFocusedComponent();
  return (
    focused !== null && tui.hasOverlay() && !containsComponent(tui, focused)
  );
}

export interface DockView extends Component {
  visibleControls?(): readonly string[];
  dispose?(): void;
}

type ViewFactory = (tui: TUI, theme: Theme, close: () => void) => DockView;
let nextId = 0;

class DockPanel extends Container implements Focusable {
  readonly capturesViewportInput = true;
  private readonly view: DockView;
  private readonly onReturn: () => void;
  private readonly onLeave: () => void;
  private readonly onDispose: () => void;
  private readonly onRendered: () => void;
  private hasFocus = false;
  closed = false;
  private locked = false;
  lastLines: readonly string[] = [];

  constructor(
    view: DockView,
    onReturn: () => void,
    onLeave: () => void,
    onDispose: () => void,
    onRendered: () => void,
  ) {
    super();
    this.view = view;
    this.onReturn = onReturn;
    this.onLeave = onLeave;
    this.onDispose = onDispose;
    this.onRendered = onRendered;
    this.addChild(view);
  }

  get focused(): boolean {
    return this.hasFocus;
  }

  set focused(value: boolean) {
    if (this.hasFocus && !value && !this.closed) {
      this.onLeave();
    }
    this.hasFocus = value;
    if (isFocusable(this.view)) {
      this.view.focused = value && !this.closed && !this.locked;
    }
    if (value && this.closed) {
      queueMicrotask(this.onReturn);
    }
  }

  override render(width: number): readonly string[] {
    if (this.closed) {
      this.onRendered();
      return [];
    }
    const lines = super.render(width);
    this.lastLines = lines;
    this.onRendered();
    return lines;
  }

  visibleControls(): readonly string[] {
    return this.view.visibleControls?.() ?? this.lastLines;
  }

  setLocked(locked: boolean): void {
    this.locked = locked;
    this.focused = this.hasFocus;
  }

  handleInput(data: string): void {
    if (!this.closed && !this.locked) {
      this.view.handleInput?.(data);
    }
  }

  dispose(): void {
    this.onDispose();
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    if (isFocusable(this.view)) {
      this.view.focused = false;
    }
    this.view.dispose?.();
  }
}

export class DockAlreadyOpenError extends Error {
  constructor() {
    super("This footer editor has already been opened");
    this.name = "DockAlreadyOpenError";
  }
}

export class DockedFocusUnsupportedError extends Error {
  constructor() {
    super("The terminal does not support docked focus");
    this.name = "DockedFocusUnsupportedError";
  }
}

export class DockHost {
  private readonly ui: Pick<ExtensionUIContext, "setWidget">;
  private readonly canRestore: () => boolean;
  private readonly visibility: DockVisibility | undefined;
  private readonly key = `session-footer:customise:${++nextId}`;
  private readonly completion = Promise.withResolvers<void>();
  private tui: FocusTUI | undefined;
  private previous: Component | null = null;
  private previousClearOnShrink: boolean | undefined;
  private panel: DockPanel | undefined;
  private guard: DockGuard | undefined;
  private closing = false;
  private removed = false;
  private yieldedToOverlay = false;

  constructor(
    ui: Pick<ExtensionUIContext, "setWidget">,
    canRestore: () => boolean,
    visibility?: DockVisibility,
  ) {
    this.ui = ui;
    this.canRestore = canRestore;
    this.visibility = visibility;
  }

  open(factory: ViewFactory): Promise<void> {
    if (this.panel !== undefined || this.closing) {
      throw new DockAlreadyOpenError();
    }
    try {
      this.ui.setWidget(
        this.key,
        (tui, theme) => {
          if (!supportsFocus(tui)) {
            throw new DockedFocusUnsupportedError();
          }
          this.tui = tui;
          this.previous = tui.getFocusedComponent();
          this.panel = new DockPanel(
            factory(tui, theme, () => this.close()),
            () => this.finish(),
            () => this.noteFocusLoss(tui),
            () => this.close(),
            () => this.rendered(),
          );
          if (this.visibility) {
            this.guard = new DockGuard(tui, this.visibility, {
              lines: () => this.panel?.visibleControls() ?? [],
              setLocked: (locked) => this.panel?.setLocked(locked),
              cancel: () => this.close(),
            });
          }
          this.previousClearOnShrink = tui.getClearOnShrink();
          tui.setClearOnShrink(true);
          tui.setFocus(this.panel);
          return this.panel;
        },
        { placement: "aboveEditor" },
      );
    } catch (error) {
      this.completion.reject(error);
    }
    return this.completion.promise;
  }

  close(): void {
    if (this.closing) {
      return;
    }
    this.closing = true;
    this.guard?.dispose();
    this.panel?.close();
    this.finish();
    if (!this.removed) {
      this.tui?.requestRender();
    }
  }

  private rendered(): void {
    if (this.closing) {
      // Removing the widget changes the tree that Pi is still rendering.
      queueMicrotask(() => this.finish());
      return;
    }
    this.guard?.rendered();
  }

  private noteFocusLoss(tui: FocusTUI): void {
    // Pi adds an overlay before moving focus, but sets the new focus after
    // clearing the panel's focus.
    this.yieldedToOverlay = tui.hasOverlay();
    if (!this.yieldedToOverlay) {
      return;
    }
    queueMicrotask(() => {
      if (!overlayHasFocus(tui)) {
        this.yieldedToOverlay = false;
      }
    });
  }

  private finish(): void {
    const { tui, panel } = this;
    if (tui && panel) {
      // An overlay can return focus to a panel that was already removed.
      if (tui.getFocusedComponent() === panel) {
        tui.setFocus(this.canRestore() ? this.previous : null);
      } else if (this.yieldedToOverlay && overlayHasFocus(tui)) {
        return;
      }
    }
    if (this.removed) {
      return;
    }
    this.removed = true;
    this.ui.setWidget(this.key, undefined);
    if (tui && this.previousClearOnShrink !== undefined) {
      try {
        tui.renderNow();
      } finally {
        tui.setClearOnShrink(this.previousClearOnShrink);
      }
    }
    this.completion.resolve();
  }
}
