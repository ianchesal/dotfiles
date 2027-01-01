// herdr-subagent core: run pi sub-agents as pi sessions in herdr panes.
//
// No pi imports here: index.ts wires this to pi, and the tests drive it with a
// fake herdr through the injected exec. Node runs this file with its built-in
// type stripping, so keep to erasable TypeScript (no enums, namespaces or
// parameter properties).
//
// Inside herdr each task gets a pane beside the caller (the first to the right,
// the rest stacked under it), a pi started in it with `herdr agent start --kind
// pi`, and its brief as the first prompt. The caller reads the report the
// sub-agent writes to a file, falling back to the pane's last screen. Outside
// herdr the task runs as a headless `pi -p` child and its stdout is the report.

import { mkdtemp, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

export interface ExecResult {
  stdout: string;
  stderr: string;
  code: number;
}

export type Exec = (
  command: string,
  args: string[],
  options: { cwd?: string; signal?: AbortSignal; timeout?: number },
) => Promise<ExecResult>;

export interface Task {
  name?: string;
  task: string;
  cwd?: string;
}

export interface Options {
  exec: Exec;
  env: Record<string, string | undefined>;
  cwd: string;
  tmpdir: string;
  background?: boolean;
  model?: string;
  signal?: AbortSignal;
  progress?: (line: string) => void;
}

export type Status = "done" | "blocked" | "failed" | "started";

export interface Result {
  name: string;
  status: Status;
  pane?: string;
  report: string;
}

const START_TIMEOUT_MS = 60_000;
const TAIL_LINES = 200;

export function inHerdr(env: Options["env"]): boolean {
  return env.HERDR_ENV === "1" && !!env.HERDR_PANE_ID;
}

export function herdrBin(env: Options["env"]): string {
  return env.HERDR_BIN || env.HERDR_BIN_PATH || "herdr";
}

// herdr agent names: [a-z][a-z0-9_-]{0,31}, unique among live agents.
export function agentName(wanted: string | undefined, index: number, taken: Set<string>): string {
  let base = (wanted || `subagent-${index + 1}`)
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "-")
    .replace(/^[^a-z]+/, "")
    .replace(/-+$/, "")
    .slice(0, 28);
  if (!base) base = `subagent-${index + 1}`;
  let name = base;
  for (let n = 2; taken.has(name); n++) name = `${base}-${n}`.slice(0, 32);
  taken.add(name);
  return name;
}

function parse(stdout: string): any {
  try {
    return JSON.parse(stdout);
  } catch {
    return undefined;
  }
}

// herdr reports CLI errors as JSON on stderr.
function errorCode(r: ExecResult): string | undefined {
  return parse(r.stderr)?.error?.code ?? parse(r.stdout)?.error?.code;
}

function errorText(r: ExecResult): string {
  return parse(r.stderr)?.error?.message ?? (r.stderr.trim() || r.stdout.trim() || `exit ${r.code}`);
}

// The first prompt. A slash command (`/skill:watch-pr <url>`) must be the start
// of the message for pi to expand it, so it is sent as is; anything else goes
// through a brief file, which keeps a long task out of the terminal's input.
export async function briefFor(task: string, dir: string, report: string | undefined): Promise<string> {
  const closing = report
    ? `When you are done, write your final report as Markdown to ${report}: what you did, what you found, the files you changed (not counting this report), and anything left open. The caller reads only that file, so make it complete. Then stop.`
    : "";
  const trimmed = task.trim();
  if (trimmed.startsWith("/") && !trimmed.includes("\n")) {
    return closing ? `${trimmed} ${closing}` : trimmed;
  }
  const file = join(dir, "task.md");
  await writeFile(file, `${trimmed}\n${closing ? `\n---\n\n${closing}\n` : ""}`);
  return `Read ${file} and carry out the task in it.`;
}

export async function runSubagents(tasks: Task[], o: Options): Promise<Result[]> {
  if (tasks.length === 0) throw new Error("subagent: no tasks given");
  if (!inHerdr(o.env)) {
    if (o.background) {
      return tasks.map((t, i) => ({
        name: t.name || `subagent-${i + 1}`,
        status: "failed" as Status,
        report: "background sub-agents need herdr: this pi is not running in a herdr pane",
      }));
    }
    return Promise.all(tasks.map((t, i) => headless(t, i, o)));
  }

  const herdr = herdrBin(o.env);
  const taken = new Set<string>();
  const listed = parse((await o.exec(herdr, ["agent", "list"], { signal: o.signal })).stdout);
  for (const a of listed?.result?.agents ?? []) if (a?.name) taken.add(a.name);

  // Splits run one at a time so the layout is predictable: the first sub-agent
  // to the right of the caller, the rest stacked under the one before.
  const slots: { task: Task; name: string; pane?: string; error?: string }[] = [];
  let anchor = o.env.HERDR_PANE_ID as string;
  for (const [i, task] of tasks.entries()) {
    const name = agentName(task.name, i, taken);
    const direction = i === 0 ? "right" : "down";
    const r = await o.exec(
      herdr,
      ["pane", "split", anchor, "--direction", direction, "--cwd", task.cwd || o.cwd, "--no-focus"],
      { signal: o.signal },
    );
    const pane = parse(r.stdout)?.result?.pane?.pane_id;
    if (r.code !== 0 || !pane) {
      slots.push({ task, name, error: `could not split a pane: ${errorText(r)}` });
      continue;
    }
    await o.exec(herdr, ["pane", "rename", pane, name], { signal: o.signal });
    slots.push({ task, name, pane });
    anchor = pane;
  }

  return Promise.all(
    slots.map((s) =>
      s.pane ? inPane(s.task, s.name, s.pane, herdr, o) : Promise.resolve({ name: s.name, status: "failed" as Status, report: s.error ?? "" }),
    ),
  );
}

async function inPane(task: Task, name: string, pane: string, herdr: string, o: Options): Promise<Result> {
  const dir = await mkdtemp(join(o.tmpdir, "pi-subagent-"));
  const report = join(dir, "report.md");
  const args = ["agent", "start", name, "--kind", "pi", "--pane", pane, "--timeout", String(START_TIMEOUT_MS)];
  if (o.model) args.push("--", "--model", o.model);
  o.progress?.(`${name}: starting pi in pane ${pane}`);
  const started = await o.exec(herdr, args, { signal: o.signal });
  if (started.code !== 0) {
    if (errorCode(started) === "agent_not_ready") {
      return {
        name,
        status: "blocked",
        pane,
        report: `pi stopped at a startup prompt (project trust?) in pane ${pane}. Ask Ian to answer it there.`,
      };
    }
    return { name, status: "failed", pane, report: `could not start pi: ${errorText(started)}` };
  }

  const message = await briefFor(task.task, dir, report);
  if (o.background) {
    o.progress?.(`${name}: working in pane ${pane}`);
    void monitorBackground(name, pane, herdr, message, report, o);
    return { name, status: "started", pane, report: `running on its own in pane ${pane}; report: ${report}` };
  }

  const promptArgs = ["agent", "prompt", name, message, "--wait"];
  o.progress?.(`${name}: working in pane ${pane}`);
  const prompted = await o.exec(herdr, promptArgs, { signal: o.signal });
  // A sub-agent that finishes or fails inside herdr's five-second activity
  // window reports as stalled; its state below says which.
  if (prompted.code !== 0 && errorCode(prompted) !== "agent_prompt_stalled") {
    return { name, status: "failed", pane, report: `could not prompt pi: ${errorText(prompted)}` };
  }

  const state = parse((await o.exec(herdr, ["agent", "get", name], { signal: o.signal })).stdout)?.result?.agent
    ?.agent_status;
  if (state === "blocked") {
    return { name, status: "blocked", pane, report: `waiting on a question or approval in pane ${pane}:\n\n${await tail(name, herdr, o)}` };
  }

  let text: string | undefined;
  try {
    text = (await readFile(report as string, "utf8")).trim();
  } catch {
    text = undefined;
  }
  if (!text) {
    // No report: keep the pane so Ian can see what happened.
    return { name, status: "failed", pane, report: `no report written; last screen of pane ${pane}:\n\n${await tail(name, herdr, o)}` };
  }
  await o.exec(herdr, ["pane", "close", pane], { signal: o.signal });
  return { name, status: "done", report: text };
}

export async function monitorBackground(
  name: string,
  pane: string,
  herdr: string,
  message: string,
  report: string,
  o: Options,
): Promise<void> {
  const label = async (text: string) => {
    await o.exec(herdr, ["pane", "rename", pane, `${name}: ${text}`], {});
  };
  const attention = async (body: string, labelText = "needs attention") => {
    await o.exec(
      herdr,
      ["notification", "show", `${name} needs attention`, "--body", body, "--sound", "request"],
      {},
    );
    await label(labelText);
  };

  try {
    const prompted = await o.exec(herdr, ["agent", "prompt", name, message, "--wait"], {});
    if (prompted.code !== 0 && errorCode(prompted) !== "agent_prompt_stalled") {
      await attention(`Could not prompt ${name}: ${errorText(prompted)}; pane ${pane} remains open.`);
      return;
    }

    const got = await o.exec(herdr, ["agent", "get", name], {});
    if (got.code !== 0) {
      await attention(`Could not read ${name}'s state: ${errorText(got)}; pane ${pane} remains open.`);
      return;
    }
    const state = parse(got.stdout)?.result?.agent?.agent_status;
    if (state === "blocked") return;
    if (state !== "done" && state !== "idle") {
      await attention(`${name} settled in unexpected state ${state ?? "unknown"}. Pane ${pane} remains open.`);
      return;
    }

    let text: string | undefined;
    try {
      text = (await readFile(report, "utf8")).trim();
    } catch {
      text = undefined;
    }
    if (!text) {
      await attention(
        `${name} stopped without a non-empty report at ${report}; it may be waiting on you; automatic cleanup has ended. Pane ${pane} remains open.`,
      );
      return;
    }

    const notified = await o.exec(
      herdr,
      ["notification", "show", `${name} finished`, "--body", `Report: ${report}`, "--sound", "done"],
      {},
    );
    if (notified.code !== 0 || parse(notified.stdout)?.result?.shown !== true) {
      await label("report ready");
      return;
    }

    const closed = await o.exec(herdr, ["pane", "close", pane], {});
    if (closed.code !== 0) {
      await attention(`Report: ${report}; could not close pane ${pane}: ${errorText(closed)}`, "close failed");
    }
  } catch (error) {
    const detail = error instanceof Error ? error.message : String(error);
    try {
      await attention(`Background cleanup failed for ${name}: ${detail}; pane ${pane} remains open.`);
    } catch {
      // The pane and any report remain untouched when even notification fails.
    }
  }
}

async function tail(name: string, herdr: string, o: Options): Promise<string> {
  const r = await o.exec(herdr, ["agent", "read", name, "--source", "recent-unwrapped", "--lines", String(TAIL_LINES)], {
    signal: o.signal,
  });
  const j = parse(r.stdout);
  return (j?.result?.text ?? j?.result?.content ?? r.stdout).trim();
}

async function headless(task: Task, index: number, o: Options): Promise<Result> {
  const name = task.name || `subagent-${index + 1}`;
  const args = ["-p", "--no-session"];
  if (o.model) args.push("--model", o.model);
  args.push(task.task);
  o.progress?.(`${name}: running headless (not in herdr)`);
  const r = await o.exec(o.env.PI_BIN || "pi", args, { cwd: task.cwd || o.cwd, signal: o.signal });
  if (r.code !== 0) return { name, status: "failed", report: errorText(r) };
  return { name, status: "done", report: r.stdout.trim() };
}

export function formatResults(results: Result[]): string {
  return results
    .map((r) => `## ${r.name}: ${r.status}${r.pane && r.status !== "done" ? ` (pane ${r.pane})` : ""}\n\n${r.report}`)
    .join("\n\n");
}
