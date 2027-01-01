# Background subagent cleanup

## Intent

Automatically close a background subagent's herdr pane after it finishes successfully, without hiding blocked, failed, or incomplete work. PR watchers are the motivating case, but the behavior belongs to every background subagent.

## Goals

- Return `background: true` tool calls immediately, as they do today.
- Use herdr's agent lifecycle rather than polling, sleeps, or self-closing prompts.
- Preserve the final report and tell Ian where to find it before closing the pane.
- Leave blocked agents, prompt failures, missing reports, and cleanup failures visible.
- Keep foreground subagent behavior unchanged.

## Non-goals and constraints

- Cleanup lasts only as long as the launching pi session and extension runtime. Exiting or reloading that session may leave a watcher pane behind.
- Do not add an external reaper, make the watcher close its own pane, or close panes merely because they are old.
- Do not change PR watching, retry, or review policy.
- A background agent must write a non-empty final report before its pane is eligible for closure.

## Approaches

1. **Parent-owned monitor (selected).** The extension starts `herdr agent prompt --wait` in a detached async task and handles the settled state. This is generic, needs no polling, and uses herdr's existing distinction between completion and `blocked`. It depends on the launching pi remaining alive.
2. **Watcher self-closing.** The `watch-pr` skill closes its own pane. This survives the caller exiting but only fixes one skill, depends on prompt compliance, and makes preserving the final output harder.
3. **External reaper.** A detached helper owns the wait and cleanup. This survives the caller but adds another process and lifecycle to manage.

Ian selected the parent-owned monitor and accepted its launching-session lifetime constraint.

## Design

`home/dot_pi/agent/extensions/herdr-subagent/core.ts` retains ownership of the background agent after returning the immediate `started` tool result:

1. Create the pane and start pi exactly as today.
2. Give background agents the same report-file instruction as foreground agents instead of setting their report path to `undefined`.
3. Start a detached monitor that submits `herdr agent prompt <name> <brief> --wait`. Do not pass the originating tool call's abort signal to this long-lived operation; cancellation of that completed tool call must not cancel the independent watcher.
4. When the wait settles, inspect the agent state:
   - `blocked`: leave the pane untouched.
   - `done` or `idle`: read the report.
   - prompt or wait failure, including an unrecoverable stall: leave the pane untouched and surface the failure through a herdr notification.
5. A successful settle with a missing or empty report is incomplete: leave the pane open and notify Ian rather than discarding the only visible output.
6. With a non-empty report, run `herdr notification show` with the agent name and report path. After that succeeds, close the pane. A notification or close failure leaves whatever still exists available for manual inspection; the report file is never deleted by cleanup.

The monitor catches all asynchronous failures so a detached rejection cannot reach pi's extension host. No timer or polling loop is introduced.

Foreground calls continue to await the prompt, read the report, and close the pane through their existing path.

## Documentation

- Update the extension and tool descriptions to say that successful background agents close after their report is preserved, while blocked or incomplete agents stay open.
- Update `home/dot_claude/skills/watch-pr/SKILL.md` so step 7 no longer assigns routine watcher-pane cleanup to Ian or the launching agent.
- Update `docs/tools/pi.md` and `AGENTS.md` to describe the new lifecycle and its launching-session limitation.

## Verification

Extend `script/tests/pi-extensions.test.ts` with a controllable fake herdr wait so the tests prove:

- background dispatch returns before the agent settles;
- `done` and `idle` preserve the report, notify with its path, and close the pane;
- `blocked`, missing-report, prompt-failure, notification-failure, and close-failure cases do not silently discard the pane or report;
- the existing fast-completion stall path still works;
- foreground behavior and headless behavior remain unchanged.

Run `script/tests/pi-extensions.test.sh`, `just lint`, and the other affected watch-pr tests. Deploy the changed extension and shared skill through scoped chezmoi applies, then verify the deployed files match the source.
