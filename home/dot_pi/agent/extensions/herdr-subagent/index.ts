// herdr-subagent: a `subagent` tool for pi whose sub-agents are pi sessions in
// herdr panes, so Ian can watch them work and talk to them. superpowers'
// subagent-driven-development and dispatching-parallel-agents look for a tool
// with this name. The logic is in core.ts (tests: script/tests/pi-extensions.test.sh).
//
// Deployed by chezmoi from Ian's dotfiles (home/dot_pi/agent/extensions/herdr-subagent);
// edit it there, not here.

import { tmpdir } from "node:os";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { formatResults, inHerdr, runSubagents, type Task } from "./core.ts";

const TaskItem = Type.Object({
  task: Type.String({ description: "The full brief: everything the sub-agent needs, since it starts with none of your context" }),
  name: Type.Optional(Type.String({ description: "Short job name, e.g. reviewer or tests-auth; becomes the herdr pane and agent name" })),
  cwd: Type.Optional(Type.String({ description: "Working directory; defaults to yours" })),
});

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "subagent",
    label: "Subagent",
    description: [
      "Delegate tasks to fresh pi sub-agents with their own context windows.",
      "Inside herdr each sub-agent is a pi session in its own pane beside yours that Ian can watch; outside herdr it runs headless.",
      "Give `task` (and optionally `name`, `cwd`) for one sub-agent, or `tasks` for several in parallel.",
      "Returns each sub-agent's final report. With background=true it returns once they have started with the report path; successful agents close their pane after a shown notification, while blocked, incomplete, or unnotified agents keep a labeled pane (herdr only).",
    ].join(" "),
    promptSnippet: "Delegate work to sub-agents in herdr panes (parallel or background)",
    promptGuidelines: [
      "Use the subagent tool whenever a skill calls for a subagent, a Task tool or parallel agents, and when Ian asks to delegate.",
      "Write each subagent task as a complete brief: the subagent sees none of this conversation.",
      "Keep parallel subagent tasks to read-only work unless each has its own worktree; subagents share your checkout.",
      "A subagent result with status blocked is waiting on a question in its herdr pane: ask Ian before answering it.",
    ],
    parameters: Type.Object({
      task: Type.Optional(Type.String({ description: "Brief for a single sub-agent" })),
      name: Type.Optional(Type.String({ description: "Job name for a single sub-agent" })),
      cwd: Type.Optional(Type.String({ description: "Working directory for a single sub-agent" })),
      tasks: Type.Optional(Type.Array(TaskItem, { description: "Several sub-agents, run in parallel" })),
      background: Type.Optional(
        Type.Boolean({ description: "Start and return without waiting (herdr only), e.g. for a PR watcher. Default false." }),
      ),
      model: Type.Optional(Type.String({ description: "Model pattern for the sub-agents (pi --model); defaults to pi's default" })),
    }),

    async execute(_toolCallId, params, signal, onUpdate, ctx) {
      const tasks: Task[] = [...(params.tasks ?? [])];
      if (params.task) tasks.unshift({ task: params.task, name: params.name, cwd: params.cwd });
      if (tasks.length === 0) {
        return { content: [{ type: "text", text: "subagent: give `task` or `tasks`" }], details: {}, isError: true };
      }
      const lines: string[] = [];
      const results = await runSubagents(tasks, {
        exec: async (command, args, options) => {
          const r = await pi.exec(command, args, options);
          return { stdout: r.stdout, stderr: r.stderr, code: r.code };
        },
        env: process.env,
        cwd: ctx.cwd,
        tmpdir: tmpdir(),
        background: params.background,
        model: params.model,
        signal,
        progress: (line) => {
          lines.push(line);
          onUpdate?.({ content: [{ type: "text", text: lines.join("\n") }], details: { where: inHerdr(process.env) ? "herdr" : "headless" } });
        },
      });
      return {
        content: [{ type: "text", text: formatResults(results) }],
        details: { results },
        isError: results.every((r) => r.status === "failed"),
      };
    },
  });
}
