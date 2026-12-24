// herdr-status: when pi writes or edits a STATUS.md inside a herdr pane, run
// Claude Code's herdr-status hook (~/.claude/hooks/herdr-status.sh) on it, so
// the task name becomes the pane title, `State: blocked` labels the pane, and
// a MacBook handoff fires a notification -- the same sidebar Claude gets. The
// hook does all the work; this only feeds it the PostToolUse-shaped JSON it
// reads and HERDR_STATUS_AGENT=pi. Outside herdr it registers nothing.
//
// Only pi's type is imported, so node can load this file in the tests
// (script/tests/pi-extensions.test.ts) with a fake pi.
//
// Deployed by chezmoi from Ian's dotfiles (home/dot_pi/agent/extensions/herdr-status);
// edit it there.

import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { basename, isAbsolute, join, resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const HOOK_TIMEOUT_MS = 10_000;

// The STATUS.md a write/edit tool call touched, as an absolute path, or nothing.
export function statusFile(toolName: string, input: unknown, cwd: string): string | undefined {
  if (toolName !== "write" && toolName !== "edit") return undefined;
  const path = (input as { path?: unknown } | undefined)?.path;
  if (typeof path !== "string" || basename(path) !== "STATUS.md") return undefined;
  return isAbsolute(path) ? path : resolve(cwd, path);
}

function runHook(hook: string, file: string, env: NodeJS.ProcessEnv): Promise<void> {
  return new Promise((done) => {
    const child = spawn("bash", [hook], {
      env: { ...env, HERDR_STATUS_AGENT: "pi" },
      stdio: ["pipe", "ignore", "ignore"],
    });
    const timer = setTimeout(() => child.kill(), HOOK_TIMEOUT_MS);
    // The hook never fails a tool call; neither does this.
    child.on("error", () => {
      clearTimeout(timer);
      done();
    });
    child.on("close", () => {
      clearTimeout(timer);
      done();
    });
    child.stdin.end(JSON.stringify({ tool_input: { file_path: file } }));
  });
}

export default function (pi: ExtensionAPI) {
  const env = process.env;
  if (env.HERDR_ENV !== "1" || !env.HERDR_PANE_ID) return;
  const hook = env.HERDR_STATUS_HOOK || join(homedir(), ".claude", "hooks", "herdr-status.sh");

  pi.on("tool_result", async (event, ctx) => {
    if (event.isError) return;
    const file = statusFile(event.toolName, event.input, ctx.cwd);
    if (!file || !existsSync(hook)) return;
    await runHook(hook, file, env);
  });
}
