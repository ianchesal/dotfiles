# Background Subagent Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Automatically preserve the report and close the herdr pane of a successfully completed background subagent while leaving blocked or incomplete work visible.

**Architecture:** `herdr-subagent` starts each background prompt through a detached parent-owned monitor using herdr's `agent prompt --wait`. The monitor inspects the settled agent, requires a non-empty report, notifies Ian with the report path, and only then closes the pane; all failure paths keep the pane available.

**Tech Stack:** TypeScript on Node's erasable-type subset, Node's built-in test runner, bash fake-herdr fixtures, chezmoi deployment.

**Spec:** `docs/superpowers/specs/2027-01-01-background-subagent-cleanup-design.md`

## Global Constraints

- Keep `core.ts` free of pi imports and limited to erasable TypeScript; `index.ts` remains the pi-facing wiring.
- Return `background: true` immediately and never poll, sleep, or add an external reaper.
- Do not pass the originating tool call's abort signal into the independent background monitor.
- Close only after `done` or `idle`, a non-empty report, and a successful herdr notification.
- Leave foreground, headless, blocked, failed, and incomplete behavior conservative and unchanged except for the specified background completion cleanup.
- Cleanup is guaranteed only while the launching pi/extension runtime remains alive.

## Review Focus

- A `blocked` agent must never lose its pane: Task 1 adds a test asserting no notification or close.
- A missing or whitespace-only report must prevent closure: Task 1 covers both inputs.
- Fast completion reported as `agent_prompt_stalled` must still clean up when a report exists: Task 1 retains and extends the stall fixture.
- Notification and close failures must not discard the report: Task 1 asserts its contents after each failure.
- Aborting the completed tool call must not abort the watcher: Task 1 records exec options and asserts monitor calls have no signal.

---

### Task 1: Parent-owned background monitor

**Files:**
- Modify: `home/dot_pi/agent/extensions/herdr-subagent/core.ts`
- Modify: `home/dot_pi/agent/extensions/herdr-subagent/index.ts`
- Test: `script/tests/pi-extensions.test.ts`
- Test runner: `script/tests/pi-extensions.test.sh`

**Interfaces:**
- Consumes: existing `Options`, `Exec`, `ExecResult`, `briefFor(...)`, and the herdr 0.9.5 `agent prompt --wait`, `agent get`, `notification show`, and `pane close` commands.
- Produces: `monitorBackground(name: string, pane: string, herdr: string, message: string, report: string, o: Options): Promise<void>`, exported from `core.ts` for direct tests. It catches its own failures and never rejects into the extension host.

- [ ] **Step 1: Write failing background lifecycle tests**

Replace the current test named `background: prompt without --wait, return at once, leave the pane` with a deferred-exec test proving `runSubagents(...)` returns `started` while its `agent prompt ... --wait` is still pending, and that no pane has closed at that point.

Extend the fake herdr with environment-controlled `done`/`idle` state, prompt failure, notification failure, close failure, and empty-report fixtures. Add direct `monitorBackground(...)` tests with these assertions:

- `done` and `idle`: the report still contains the subagent's text, `notification show` includes its absolute path, and `pane close w1:p11` follows the notification.
- `blocked`: neither notification nor close occurs.
- missing and whitespace-only reports: a request-attention notification occurs and close does not.
- prompt failure other than `agent_prompt_stalled`: a request-attention notification occurs and close does not.
- stalled fast completion with a report: notification and close still occur.
- notification failure: close is not attempted and the report remains readable.
- close failure: the report remains readable and a second notification says the pane could not be closed.
- every monitor-owned exec receives no `options.signal`, even when `Options.signal` is aborted;
- an unexpectedly rejected exec is contained by the monitor (`assert.doesNotReject(...)`) and never closes the pane.

Keep the existing foreground, parallel, headless, naming, and status-extension tests unchanged.

- [ ] **Step 2: Run the focused tests and verify they fail**

Run: `node --test --test-name-pattern='background|blocked|stalled|report' script/tests/pi-extensions.test.ts`

Expected: FAIL because `monitorBackground` is not exported and background mode currently returns without `--wait`, notification, or completion cleanup.

- [ ] **Step 3: Implement the monitor and wire background dispatch to it**

In `core.ts`:

- Always allocate `join(dir, "report.md")`, including for background tasks, so `briefFor(...)` requests a final report in both modes.
- After a successful background `agent start`, call `void monitorBackground(name, pane, herdr, message, report, o)` and immediately return the existing `started` result. Do not await the prompt in `inPane`.
- Keep the foreground prompt and report path unchanged apart from the now-non-optional local report path.

Implement `monitorBackground(...)` with one top-level failure boundary:

1. Execute `agent prompt <name> <message> --wait` with `{}` rather than `{ signal: o.signal }`.
2. Accept `agent_prompt_stalled` for state/report inspection; for other prompt failures, notify with `--sound request` and leave the pane open.
3. Read `agent get <name>` without the originating signal. Return without closing for `blocked`; notify and return for states other than `done` or `idle`.
4. Read and trim the report. Notify and leave the pane open when it is missing or empty.
5. Run `notification show "<name> finished" --body "Report: <absolute report path>" --sound done`. Only after success, execute `pane close <pane>`.
6. If close fails, retain the report and issue a request-attention notification naming the pane and error. Catch unexpected exceptions, make a best-effort request-attention notification, and never rethrow.

Use no timer, retry loop, or transcript fallback.

- [ ] **Step 4: Update the tool-facing lifecycle description**

In `index.ts`, state that background calls return after starting, successful agents write a report and are closed after Ian receives its path, and blocked or incomplete agents keep their panes. Keep the `background` parameter and result schema unchanged.

- [ ] **Step 5: Run the extension tests and verify they pass**

Run: `script/tests/pi-extensions.test.sh`

Expected: all tests PASS, including the unchanged foreground and headless cases.

- [ ] **Step 6: Commit the monitor and tests**

```bash
git add home/dot_pi/agent/extensions/herdr-subagent/core.ts home/dot_pi/agent/extensions/herdr-subagent/index.ts script/tests/pi-extensions.test.ts
git commit -m "Clean up completed background subagents"
```

### Task 2: Document and deploy the lifecycle

**Files:**
- Modify: `home/dot_claude/skills/watch-pr/SKILL.md`
- Modify: `docs/tools/pi.md`
- Modify: `AGENTS.md`
- Modify: `STATUS.md` (local only; never commit)

**Interfaces:**
- Consumes: Task 1's parent-owned monitor and its report-then-notify-then-close behavior.
- Produces: user and agent documentation that no longer assigns routine successful watcher-pane cleanup to Ian.

- [ ] **Step 1: Update the watcher and pi documentation**

In `watch-pr` step 7, retain closing the separate `pr-checks` pane, but say a pi background watcher writes its final report and the launching extension notifies Ian and closes the watcher pane after successful completion. Note that an exited launching session can still require manual cleanup.

In `docs/tools/pi.md` and `AGENTS.md`, describe the same background lifecycle and lifetime limitation. Preserve the existing statement that blocked subagents keep their panes and the foreground report behavior.

- [ ] **Step 2: Run all affected verification**

Run: `script/tests/pi-extensions.test.sh && script/tests/watch-pr-wait.test.sh && just lint`

Expected: all tests and lint checks PASS.

- [ ] **Step 3: Commit the documentation**

```bash
git add home/dot_claude/skills/watch-pr/SKILL.md docs/tools/pi.md AGENTS.md
git commit -m "Document automatic PR watcher cleanup"
```

- [ ] **Step 4: Preview and deploy only the changed live paths**

Run:

```bash
chezmoi --source "$(git rev-parse --show-toplevel)" diff ~/.pi/agent/extensions/herdr-subagent ~/.claude/skills/watch-pr
chezmoi --source "$(git rev-parse --show-toplevel)" apply ~/.pi/agent/extensions/herdr-subagent ~/.claude/skills/watch-pr
chezmoi --source "$(git rev-parse --show-toplevel)" diff ~/.pi/agent/extensions/herdr-subagent ~/.claude/skills/watch-pr
```

Expected: the first diff contains only this change, and the post-apply diff is empty. Do not commit or force-add `STATUS.md`; update it locally with the implementation and deployment result.
