// Tests for our pi extensions (herdr-subagent core, herdr-status), driven by node's test
// runner against a fake herdr and a fake pi (both shell scripts written here).
// Run through script/tests/pi-extensions.test.sh, which checks that node can
// strip TypeScript types first.

import { execFile } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import assert from "node:assert/strict";
import { agentName, briefFor, type Exec, runSubagents } from "../../home/dot_pi/agent/extensions/herdr-subagent/core.ts";
import * as backgroundCore from "../../home/dot_pi/agent/extensions/herdr-subagent/core.ts";

const work = mkdtempSync(join(tmpdir(), "herdr-subagent-test-"));
const log = join(work, "calls.log");

// The fake herdr logs every call and answers like herdr 0.9.5. FAKE_MODE picks
// how the sub-agent behaves: report (writes the report file named in its
// brief), silent (writes nothing), blocked, stall (prompt reports
// agent_prompt_stalled but the report is there), not_ready (stuck at startup).
const fakeHerdr = join(work, "herdr");
writeFileSync(
  fakeHerdr,
  `#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >>"${log}"
mode=\${FAKE_MODE:-report}
case "$1 \${2:-}" in
  "agent list") echo '{"result":{"agents":[{"name":"reviewer"}]}}' ;;
  "pane split") n=$(grep -c '^pane split' "${log}"); echo "{\\"result\\":{\\"pane\\":{\\"pane_id\\":\\"w1:p1$n\\"}}}" ;;
  "pane rename") echo '{"result":{"type":"ok"}}' ;;
  "pane close")
    if [ "\${FAKE_CLOSE_ERROR:-}" = 1 ]; then echo '{"error":{"code":"close_failed","message":"cannot close"}}' >&2; exit 1; fi
    echo '{"result":{"type":"ok"}}' ;;
  "agent start")
    if [ "$mode" = not_ready ]; then echo '{"error":{"code":"agent_not_ready","message":"startup prompt"}}' >&2; exit 1; fi
    echo '{"result":{"type":"agent_started"}}' ;;
  "agent prompt")
    if [ "$mode" = prompt_error ]; then echo '{"error":{"code":"prompt_failed","message":"cannot prompt"}}' >&2; exit 1; fi
    msg=$4
    report=
    if [[ $msg == Read\\ * ]]; then
      file=\${msg#Read }; file=\${file%% and carry*}
      report=$(grep -o '/[^ ]*report.md' "$file" || true)
    else
      report=$(grep -o '/[^ ]*report.md' <<<"$msg" || true)
    fi
    if [ -n "$report" ] && { [ "$mode" = report ] || [ "$mode" = stall ]; }; then echo "REPORT from $3" >"$report"; fi
    if [ -n "$report" ] && [ "$mode" = whitespace ]; then printf '  \n' >"$report"; fi
    if [ "$mode" = stall ]; then echo '{"error":{"code":"agent_prompt_stalled","message":"no activity"}}' >&2; exit 1; fi
    echo '{"result":{"type":"ok"}}' ;;
  "agent get")
    s=\${FAKE_AGENT_STATUS:-idle}; [ "$mode" = blocked ] && s=blocked
    echo "{\\"result\\":{\\"agent\\":{\\"agent_status\\":\\"$s\\"}}}" ;;
  "notification show")
    if [ "\${FAKE_NOTIFY_ERROR:-}" = 1 ]; then echo '{"error":{"code":"notify_failed","message":"cannot notify"}}' >&2; exit 1; fi
    if [ "\${FAKE_NOTIFY_SHOWN:-}" = false ]; then echo '{"result":{"shown":false,"reason":"no_foreground_client"}}'; else echo '{"result":{"shown":true}}'; fi ;;
  "agent read") echo "last screen of $3" ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
`,
);
chmodSync(fakeHerdr, 0o755);

const fakePi = join(work, "pi");
writeFileSync(fakePi, `#!/usr/bin/env bash\nprintf 'pi %s\\n' "$*" >>"${log}"\necho "headless answer: \${@: -1}"\n`);
chmodSync(fakePi, 0o755);

const exec: Exec = (command, args, options) =>
  new Promise((resolve) => {
    execFile(command, args, { cwd: options.cwd, env: process.env }, (err, stdout, stderr) => {
      resolve({ stdout, stderr, code: err ? ((err as any).code ?? 1) : 0 });
    });
  });

function herdrEnv(mode = "report") {
  process.env.FAKE_MODE = mode;
  for (const key of ["FAKE_AGENT_STATUS", "FAKE_CLOSE_ERROR", "FAKE_NOTIFY_ERROR", "FAKE_NOTIFY_SHOWN"]) delete process.env[key];
  writeFileSync(log, "");
  return { HERDR_ENV: "1", HERDR_PANE_ID: "w1:p1", HERDR_BIN: fakeHerdr };
}

function calls(): string[] {
  return readFileSync(log, "utf8").trim().split("\n").filter(Boolean);
}

const base = { exec, cwd: work, tmpdir: work };

test("agent names are valid herdr names and unique", () => {
  const taken = new Set(["reviewer"]);
  assert.equal(agentName("Reviewer", 0, taken), "reviewer-2");
  assert.equal(agentName("Tests: Auth!", 1, taken), "tests-auth");
  assert.equal(agentName("42 things", 2, taken), "things");
  assert.equal(agentName(undefined, 3, taken), "subagent-4");
  assert.ok(agentName("x".repeat(60), 4, taken).length <= 32);
});

test("a slash command is sent as the message itself; prose goes through a brief file", async () => {
  const dir = mkdtempSync(join(work, "brief-"));
  assert.equal(await briefFor("/skill:watch-pr https://x/pull/1", dir, undefined), "/skill:watch-pr https://x/pull/1");
  const command = await briefFor("/skill:review", dir, join(dir, "report.md"));
  assert.ok(command.startsWith("/skill:review When you are done"));
  const msg = await briefFor("Review the diff.\nBe brief.", dir, join(dir, "report.md"));
  assert.match(msg, /^Read .*task\.md and carry out the task in it\.$/);
  const brief = readFileSync(join(dir, "task.md"), "utf8");
  assert.match(brief, /Review the diff\./);
  assert.match(brief, /report\.md/);
});

test("in herdr: split, start pi, prompt, read the report, close the pane", async () => {
  const [r] = await runSubagents([{ name: "reviewer", task: "Review it." }], { ...base, env: herdrEnv() });
  assert.equal(r.status, "done");
  assert.equal(r.name, "reviewer-2");
  assert.equal(r.report, "REPORT from reviewer-2");
  const c = calls();
  assert.ok(c.includes("pane split w1:p1 --direction right --cwd " + work + " --no-focus"));
  assert.ok(c.some((l) => l.startsWith("agent start reviewer-2 --kind pi --pane w1:p11")));
  assert.ok(c.some((l) => l.startsWith("agent prompt reviewer-2 Read ") && l.endsWith("--wait")));
  assert.ok(c.includes("pane close w1:p11"));
});

test("parallel tasks: first pane to the right, the rest stacked under it", async () => {
  const rs = await runSubagents(
    [
      { name: "a", task: "one" },
      { name: "b", task: "two" },
      { name: "c", task: "three" },
    ],
    { ...base, env: herdrEnv() },
  );
  assert.deepEqual(rs.map((r) => r.status), ["done", "done", "done"]);
  const splits = calls().filter((l) => l.startsWith("pane split"));
  assert.deepEqual(
    splits.map((l) => l.split(" ").slice(2, 5).join(" ")),
    ["w1:p1 --direction right", "w1:p11 --direction down", "w1:p12 --direction down"],
  );
});

test("a model is passed to pi after --", async () => {
  await runSubagents([{ task: "x" }], { ...base, env: herdrEnv(), model: "openrouter/~google/gemini-neon-latest" });
  assert.ok(calls().some((l) => l.endsWith("-- --model openrouter/~google/gemini-neon-latest")));
});

test("background: returns started while prompt --wait is pending", async () => {
  let releasePrompt: ((r: { stdout: string; stderr: string; code: number }) => void) | undefined;
  let promptArgs: string[] = [];
  let markPromptStarted: (() => void) | undefined;
  const promptStarted = new Promise<void>((resolve) => {
    markPromptStarted = resolve;
  });
  const pending = new Promise<{ stdout: string; stderr: string; code: number }>((resolve) => {
    releasePrompt = resolve;
  });
  const deferredExec: Exec = (command, args, options) => {
    if (args[0] === "agent" && args[1] === "prompt") {
      promptArgs = args;
      markPromptStarted?.();
      return pending;
    }
    return exec(command, args, options);
  };
  const dispatch = runSubagents([{ name: "watch-pr-1", task: "/skill:watch-pr https://x/pull/1" }], {
    ...base,
    exec: deferredExec,
    env: herdrEnv(),
    background: true,
  });
  await promptStarted;
  const outcome: any = await Promise.race([dispatch, new Promise((resolve) => setImmediate(() => resolve("pending")))]);
  if (outcome === "pending") {
    releasePrompt?.({ stdout: '{"result":{"type":"ok"}}', stderr: "", code: 0 });
    await dispatch;
  }
  assert.notEqual(outcome, "pending");
  assert.equal(outcome[0].status, "started");
  assert.equal(outcome[0].pane, "w1:p11");
  assert.ok(outcome[0].report.includes("report.md"));
  assert.ok(promptArgs.includes("--wait"));
  assert.ok(!calls().some((l) => l.startsWith("pane close")));
});

async function runMonitor(mode = "report", extraEnv: Record<string, string> = {}, execOverride?: Exec) {
  const env = herdrEnv(mode);
  Object.assign(process.env, extraEnv);
  const dir = mkdtempSync(join(work, "background-monitor-"));
  const report = join(dir, "report.md");
  await backgroundCore.monitorBackground(
    "watch-pr-1",
    "w1:p11",
    fakeHerdr,
    `Finish the task and write ${report}`,
    report,
    { ...base, env, ...(execOverride ? { exec: execOverride } : {}) },
  );
  return { report, c: calls() };
}

for (const state of ["done", "idle"]) {
  test(`background monitor: ${state} preserves the report, notifies, then closes`, async () => {
    const { report, c } = await runMonitor("report", { FAKE_AGENT_STATUS: state });
    assert.equal(readFileSync(report, "utf8"), "REPORT from watch-pr-1\n");
    const notification = c.findIndex((l) => l.startsWith("notification show"));
    const close = c.findIndex((l) => l === "pane close w1:p11");
    assert.ok(notification >= 0);
    assert.ok(c[notification].includes(`Report: ${report}`), c.join("\n"));
    assert.ok(c[notification].endsWith("--sound done"));
    assert.ok(close > notification);
  });
}

test("background monitor: blocked leaves the pane untouched", async () => {
  const { c } = await runMonitor("blocked");
  assert.ok(!c.some((l) => l.startsWith("notification show") || l.startsWith("pane close")));
});

for (const mode of ["silent", "whitespace"]) {
  test(`background monitor: ${mode} report requests attention and keeps the pane`, async () => {
    const { c } = await runMonitor(mode);
    assert.ok(c.some((l) => l.startsWith("notification show") && l.endsWith("--sound request")));
    assert.ok(c.join("\n").includes("may be waiting on you; automatic cleanup has ended"));
    assert.ok(!c.some((l) => l.startsWith("pane close")));
  });
}

test("background monitor: prompt failure requests attention and keeps the pane", async () => {
  const { c } = await runMonitor("prompt_error");
  assert.ok(c.some((l) => l.startsWith("notification show") && l.endsWith("--sound request")));
  assert.ok(c.includes("pane rename w1:p11 watch-pr-1: needs attention"));
  assert.ok(!c.some((l) => l.startsWith("pane close")));
});

test("background monitor: stalled fast completion still closes after its report", async () => {
  const { report, c } = await runMonitor("stall");
  assert.equal(readFileSync(report, "utf8"), "REPORT from watch-pr-1\n");
  assert.ok(c.some((l) => l.startsWith("notification show")));
  assert.ok(c.includes("pane close w1:p11"));
});

test("background monitor: notification failure labels the pane and preserves the report", async () => {
  const { report, c } = await runMonitor("report", { FAKE_NOTIFY_ERROR: "1" });
  assert.equal(readFileSync(report, "utf8"), "REPORT from watch-pr-1\n");
  assert.ok(c.includes("pane rename w1:p11 watch-pr-1: report ready"));
  assert.ok(!c.some((l) => l.startsWith("pane close")));
});

test("background monitor: shown false labels the pane and prevents closure", async () => {
  const { report, c } = await runMonitor("report", { FAKE_NOTIFY_SHOWN: "false" });
  assert.equal(readFileSync(report, "utf8"), "REPORT from watch-pr-1\n");
  assert.ok(c.includes("pane rename w1:p11 watch-pr-1: report ready"));
  assert.ok(!c.some((l) => l.startsWith("pane close")));
});

test("background monitor: close failure preserves the report and requests attention", async () => {
  const { report, c } = await runMonitor("report", { FAKE_CLOSE_ERROR: "1" });
  assert.equal(readFileSync(report, "utf8"), "REPORT from watch-pr-1\n");
  const notifications = c.filter((l) => l.startsWith("notification show"));
  assert.equal(notifications.length, 2);
  assert.match(notifications[1], /could not close/);
  assert.ok(notifications[1].endsWith("--sound request"));
  assert.ok(c.includes("pane rename w1:p11 watch-pr-1: close failed"));
});

test("background monitor: never inherits the originating abort signal", async () => {
  const signals: (AbortSignal | undefined)[] = [];
  const trackingExec: Exec = (command, args, options) => {
    signals.push(options.signal);
    return exec(command, args, options);
  };
  const controller = new AbortController();
  controller.abort();
  const env = herdrEnv();
  const dir = mkdtempSync(join(work, "background-signal-"));
  const report = join(dir, "report.md");
  await backgroundCore.monitorBackground("watch-pr-1", "w1:p11", fakeHerdr, `Write ${report}`, report, {
    ...base,
    env,
    exec: trackingExec,
    signal: controller.signal,
  });
  assert.ok(signals.length > 0);
  assert.ok(signals.every((signal) => signal === undefined));
});

test("background monitor: contains an unexpectedly rejected exec", async () => {
  const attempted: string[] = [];
  const rejectingExec: Exec = (_command, args) => {
    attempted.push(args.join(" "));
    return Promise.reject(new Error("unexpected exec failure"));
  };
  await assert.doesNotReject(runMonitor("report", {}, rejectingExec));
  assert.ok(!attempted.some((line) => line.startsWith("pane close")));
});

test("blocked: the pane stays open and its screen comes back", async () => {
  const [r] = await runSubagents([{ name: "q", task: "ask" }], { ...base, env: herdrEnv("blocked") });
  assert.equal(r.status, "blocked");
  assert.match(r.report, /last screen of q/);
  assert.ok(!calls().some((l) => l.startsWith("pane close")));
});

test("a prompt that stalls because the agent finished fast still yields its report", async () => {
  const [r] = await runSubagents([{ name: "fast", task: "quick" }], { ...base, env: herdrEnv("stall") });
  assert.equal(r.status, "done");
  assert.equal(r.report, "REPORT from fast");
});

test("no report file: failed, pane kept, screen returned", async () => {
  const [r] = await runSubagents([{ name: "quiet", task: "x" }], { ...base, env: herdrEnv("silent") });
  assert.equal(r.status, "failed");
  assert.match(r.report, /no report written/);
  assert.ok(!calls().some((l) => l.startsWith("pane close")));
});

test("pi stuck at a startup prompt reports blocked", async () => {
  const [r] = await runSubagents([{ name: "trust", task: "x" }], { ...base, env: herdrEnv("not_ready") });
  assert.equal(r.status, "blocked");
  assert.match(r.report, /startup prompt/);
});

test("outside herdr: headless pi -p, stdout is the report", async () => {
  writeFileSync(log, "");
  const [r] = await runSubagents([{ task: "do it" }], { ...base, env: { PI_BIN: fakePi } });
  assert.equal(r.status, "done");
  assert.equal(r.report, "headless answer: do it");
  assert.ok(calls().includes("pi -p --no-session do it"));
});

test("outside herdr, background is refused", async () => {
  const [r] = await runSubagents([{ task: "x" }], { ...base, env: {}, background: true });
  assert.equal(r.status, "failed");
  assert.match(r.report, /need herdr/);
});

// herdr-status: a fake pi collects the extension's handlers; a stand-in hook
// records what the extension feeds it.
import herdrStatus, { statusFile } from "../../home/dot_pi/agent/extensions/herdr-status/index.ts";

test("statusFile: only write/edit of a STATUS.md, resolved against cwd", () => {
  assert.equal(statusFile("write", { path: "STATUS.md" }, "/repo"), "/repo/STATUS.md");
  assert.equal(statusFile("edit", { path: "/abs/STATUS.md" }, "/repo"), "/abs/STATUS.md");
  assert.equal(statusFile("write", { path: "README.md" }, "/repo"), undefined);
  assert.equal(statusFile("bash", { path: "STATUS.md" }, "/repo"), undefined);
  assert.equal(statusFile("write", {}, "/repo"), undefined);
});

function loadStatus(env: Record<string, string | undefined>) {
  const handlers: Record<string, (event: unknown, ctx: unknown) => Promise<void>> = {};
  const saved = { ...process.env };
  Object.assign(process.env, env);
  for (const [k, v] of Object.entries(env)) if (v === undefined) delete process.env[k];
  try {
    herdrStatus({ on: (name: string, fn: (e: unknown, c: unknown) => Promise<void>) => (handlers[name] = fn) } as never);
  } finally {
    for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k];
    Object.assign(process.env, saved);
  }
  return handlers;
}

const statusHook = join(work, "status-hook.sh");
const statusLog = join(work, "status-hook.log");
writeFileSync(statusHook, `#!/usr/bin/env bash\n{ cat; echo " agent=$HERDR_STATUS_AGENT"; } >>"${statusLog}"\n`);
chmodSync(statusHook, 0o755);

test("herdr-status: outside herdr it registers nothing", () => {
  assert.deepEqual(Object.keys(loadStatus({ HERDR_ENV: undefined, HERDR_PANE_ID: undefined })), []);
});

test("herdr-status: a STATUS.md write runs the hook as pi; other tools and errors don't", async () => {
  writeFileSync(statusLog, "");
  const h = loadStatus({ HERDR_ENV: "1", HERDR_PANE_ID: "w1:p1", HERDR_STATUS_HOOK: statusHook });
  await h.tool_result({ toolName: "write", input: { path: "STATUS.md" }, isError: false }, { cwd: "/repo" });
  await h.tool_result({ toolName: "write", input: { path: "notes.md" }, isError: false }, { cwd: "/repo" });
  await h.tool_result({ toolName: "edit", input: { path: "STATUS.md" }, isError: true }, { cwd: "/repo" });
  assert.equal(readFileSync(statusLog, "utf8"), '{"tool_input":{"file_path":"/repo/STATUS.md"}} agent=pi\n');
});

test("herdr-status: a missing hook is not an error", async () => {
  const h = loadStatus({ HERDR_ENV: "1", HERDR_PANE_ID: "w1:p1", HERDR_STATUS_HOOK: join(work, "nope.sh") });
  await h.tool_result({ toolName: "write", input: { path: "STATUS.md" }, isError: false }, { cwd: "/repo" });
});
