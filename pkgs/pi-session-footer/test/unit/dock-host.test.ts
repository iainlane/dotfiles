import type { ExtensionUIContext } from "@earendil-works/pi-coding-agent";
import {
  Container,
  Input,
  Text,
  TuiAltScreen,
  type Component,
  type TuiMode,
} from "@earendil-works/pi-tui";
import { describe, expect, it, onTestFinished, vi } from "vitest";
import type { DockVisibility } from "#footer/ui/dock/dock-guard.ts";
import { DockHost } from "#footer/ui/dock/dock-host.ts";
import { editorFixture } from "#test/support/editor.ts";
import { runtimeFixture } from "#test/support/runtime.ts";

async function harness(visibility?: DockVisibility, mode: TuiMode = "regular") {
  const editor = editorFixture();
  const tui =
    mode === "fullscreen" ? new TuiAltScreen(editor.tui.terminal) : editor.tui;
  const { context } = await runtimeFixture();
  const theme = context.ui.theme;
  const root = new Container();
  const original = new Input();
  original.setValue("draft 界é");
  root.addChild(original);
  if (tui instanceof TuiAltScreen) {
    tui.setLayoutRoot(root);
    tui.start();
    onTestFinished(() => tui.stop());
  } else {
    tui.addChild(root);
  }
  tui.setFocus(original);
  const widgetContainer = new Container();
  root.addChild(widgetContainer);
  const widgets = new Map<string, Component & { dispose?(): void }>();
  const ui: Pick<ExtensionUIContext, "setWidget"> = {
    setWidget(key, content) {
      const previous = widgets.get(key);
      if (previous) {
        previous.dispose?.();
        widgets.delete(key);
      }
      if (typeof content === "function") {
        const component = content(tui, theme);
        widgets.set(key, component);
      }
      widgetContainer.clear();
      for (const widget of widgets.values()) {
        widgetContainer.addChild(widget);
      }
    },
  };
  let owned = true;
  const host = new DockHost(ui, () => owned, visibility);
  return {
    tui,
    root,
    original,
    widgets,
    host,
    loseOwnership: () => {
      owned = false;
    },
  };
}

it.each([false, true])(
  "restores the original input and clear-on-shrink=%s",
  async (clearOnShrink) => {
    const h = await harness();
    h.tui.setClearOnShrink(clearOnShrink);
    const field = new Input();
    const opened = h.host.open(() => field);
    expect({
      field: field.focused,
      original: h.original.focused,
      widgets: h.widgets.size,
      clear: h.tui.getClearOnShrink(),
    }).toStrictEqual({ field: true, original: false, widgets: 1, clear: true });
    h.host.close();
    h.host.close();
    await opened;
    expect({
      focus: h.tui.getFocusedComponent() === h.original,
      draft: h.original.getValue(),
      widgets: h.widgets.size,
      clear: h.tui.getClearOnShrink(),
    }).toStrictEqual({
      focus: true,
      draft: "draft 界é",
      widgets: 0,
      clear: clearOnShrink,
    });
  },
);

it("waits for a nested overlay to release its native return target", async () => {
  const h = await harness();
  const opened = h.host.open(() => new Input());
  const popup = new Input();
  const overlay = h.tui.showOverlay(popup);
  h.host.close();
  h.tui.renderNow();
  await Promise.resolve();
  expect({
    popup: h.tui.getFocusedComponent() === popup,
    widgets: h.widgets.size,
  }).toStrictEqual({ popup: true, widgets: 1 });
  overlay.hide();
  await opened;
  expect({
    focus: h.tui.getFocusedComponent() === h.original,
    widgets: h.widgets.size,
  }).toStrictEqual({ focus: true, widgets: 0 });
});

describe.each(["regular", "fullscreen"] as const)("%s renderer", (mode) => {
  it.each([false, true])(
    "closes after an overlay yields focus to the editor (settled: %s)",
    async (settled) => {
      const h = await harness(undefined, mode);
      const opened = h.host.open(() => new Input());
      const overlay = h.tui.showOverlay(new Input());
      if (settled) {
        await Promise.resolve();
      }
      overlay.unfocus({ target: h.original });
      h.host.close();
      expect({
        focus: h.tui.getFocusedComponent() === h.original,
        overlay: h.tui.hasOverlay(),
        widgets: h.widgets.size,
        close: await Promise.race([opened, Promise.resolve("pending")]),
      }).toStrictEqual({
        focus: true,
        overlay: true,
        widgets: 0,
        close: undefined,
      });
      overlay.hide();
    },
  );

  it.each([false, true])(
    "finishes a deferred close after an overlay yields focus (hidden: %s)",
    async (hidden) => {
      const h = await harness(undefined, mode);
      const opened = h.host.open(() => new Input());
      const overlay = h.tui.showOverlay(new Input());
      await Promise.resolve();
      h.host.close();

      overlay.unfocus({ target: h.original });
      overlay.setHidden(hidden);
      h.tui.renderNow();
      await Promise.resolve();
      expect({
        focus: h.tui.getFocusedComponent() === h.original,
        widgets: h.widgets.size,
        close: await Promise.race([opened, Promise.resolve("pending")]),
      }).toStrictEqual({ focus: true, widgets: 0, close: undefined });
      overlay.hide();
    },
  );
  it.each([false, true])(
    "redirects focus returned to a removed dock (still owns editor: %s)",
    async (owned) => {
      const h = await harness(undefined, mode);
      const opened = h.host.open(() => new Input());
      const overlay = h.tui.showOverlay(new Input());
      overlay.unfocus({ target: h.original });
      h.host.close();
      await opened;

      if (!owned) {
        h.loseOwnership();
      }
      overlay.focus();
      overlay.hide();
      await Promise.resolve();

      expect({
        focus: h.tui.getFocusedComponent(),
        widgets: h.widgets.size,
      }).toStrictEqual({ focus: owned ? h.original : null, widgets: 0 });
    },
  );
});

it("closes while an overlay opened from another component has focus", async () => {
  const h = await harness();
  const opened = h.host.open(() => new Input());
  const other = new Input();
  h.root.addChild(other);
  h.tui.setFocus(other);
  const popup = new Input();
  const overlay = h.tui.showOverlay(popup);
  h.host.close();
  const closed = {
    popup: h.tui.getFocusedComponent() === popup,
    widgets: h.widgets.size,
  };
  overlay.hide();
  expect({
    closed,
    focus: h.tui.getFocusedComponent() === other,
  }).toStrictEqual({ closed: { popup: true, widgets: 0 }, focus: true });
  await opened;
});

it("does not restore an editor after another component takes ownership", async () => {
  const h = await harness();
  const opened = h.host.open(() => new Input());
  const replacement = new Input();
  h.root.addChild(replacement);
  h.loseOwnership();
  h.tui.setFocus(replacement);
  h.host.close();
  await opened;
  expect({
    replacement: h.tui.getFocusedComponent() === replacement,
    original: h.original.focused,
    widgets: h.widgets.size,
  }).toStrictEqual({ replacement: true, original: false, widgets: 0 });
});

it.each([
  { preview: [], paused: false },
  { preview: ["footer row"], paused: true },
])(
  "pauses only when a non-empty preview is missing: $preview",
  async ({ preview, paused }) => {
    const setPreviewVisible = vi.fn<DockVisibility["setPreviewVisible"]>();
    const h = await harness({
      previewLines: () => preview,
      setPreviewVisible,
      theme: () => ({ fg: (_colour, text) => text }),
      keys: { matches: () => false, getKeys: () => [] },
    });
    const opened = h.host.open(() => new Text("controls"));
    h.tui.renderNow();
    await Promise.resolve();
    const state = {
      overlay: h.tui.hasOverlay(),
      hidden: setPreviewVisible.mock.calls,
    };
    h.host.close();
    await opened;
    expect(state).toStrictEqual({
      overlay: paused,
      hidden: paused ? [[false]] : [],
    });
  },
);
