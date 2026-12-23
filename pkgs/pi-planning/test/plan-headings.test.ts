import { homedir } from "node:os";
import { join } from "node:path";
import type {
  ToolCallLabelContext,
  ToolRendererResolver,
} from "@earendil-works/pi-coding-agent";
import { expect, it } from "vitest";
import { registerPlanHeadings } from "#planning/plan-headings.ts";

const cwd = join(homedir(), "heading-fixture");
const directory = join(cwd, "agent", "plans");

it.each([
  {
    tool: "write",
    args: { path: `${directory}/draft.md` },
    label: "Updated plan",
  },
  {
    tool: "edit",
    args: { path: "agent/plans/draft.md" },
    label: "Updated plan",
  },
  {
    tool: "write",
    args: { path: `@${directory}/draft.md` },
    label: "Delegated heading",
  },
  {
    tool: "write",
    args: { path: "agent/plans/@draft.md" },
    label: "Updated plan",
  },
  {
    tool: "edit",
    args: { path: "~/heading-fixture/agent/plans/draft.md" },
    label: "Updated plan",
  },
  {
    tool: "write",
    args: { path: `${directory}/draft\u00A0name.md` },
    label: "Updated plan",
  },
  {
    tool: "write",
    args: { file_path: `${directory}/legacy.md` },
    label: "Updated plan",
  },
  {
    tool: "write",
    args: { path: `${directory}-other/draft.md` },
    label: "Delegated heading",
  },
  {
    tool: "edit",
    args: { path: "agent/plans/../../project.ts" },
    label: "Delegated heading",
  },
  { tool: "write", args: { path: directory }, label: "Delegated heading" },
  { tool: "write", args: {}, label: "Delegated heading" },
  { tool: "write", args: { path: 42 }, label: "Delegated heading" },
  {
    tool: "write",
    args: {
      path: "project.ts",
      file_path: `${directory}/not-the-execution-target.md`,
    },
    label: "Delegated heading",
  },
  {
    tool: "apply_patch",
    args: { path: `${directory}/draft.md` },
    label: "Delegated heading",
  },
])(
  "composes a lexical plan heading for $tool $args",
  ({ tool, args, label }) => {
    const resolvers: ToolRendererResolver[] = [];
    registerPlanHeadings(
      {
        registerToolRenderer: (resolver) => {
          resolvers.push(resolver);
        },
      },
      directory,
    );
    const resolver = resolvers[0];
    if (!resolver) {
      throw new Error("Expected a planning heading resolver");
    }
    const renderers = {
      renderShell: "self",
      resolveCallLabel: (input: unknown, context: ToolCallLabelContext) =>
        `Delegated heading for ${context.toolName} in ${context.cwd} with ${JSON.stringify(input)}`,
    } as const;
    const resolved = resolver(tool, () => renderers);
    expect({
      label: resolved?.resolveCallLabel?.(args, { toolName: tool, cwd }),
      shell: resolved?.renderShell,
    }).toStrictEqual({
      label:
        label === "Updated plan"
          ? label
          : `Delegated heading for ${tool} in ${cwd} with ${JSON.stringify(args)}`,
      shell: "self",
    });
  },
);
