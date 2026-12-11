# vln-dispatch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `/vln-dispatch` skill that puts Ian's open VLN tickets on a board and a `pool.sh` script that keeps N `fix-vuln` workers running in herdr, one per repo, with a live view.

**Architecture:** Claude (SKILL.md) reads Jira through the Atlassian MCP, sorts tickets into a TSV board and hands it to `pool.sh enqueue`. `pool.sh run` loops every minute in a herdr side pane: it derives each started ticket's state from its state files, `herdr`, `git` and `gh`, starts workers through `add-worktree.sh` while slots are free, and redraws the view. Workers record how they ended with `pool.sh outcome`.

**Tech Stack:** bash (3.2 compatible), jq, git, gh, herdr 0.9.5, chezmoi, Markdown skills.

**Spec:** `docs/superpowers/specs/2026-12-11-vln-dispatch-design.md`

## Global Constraints

- bash 3.2 compatible: no `mapfile`, no associative arrays, no `${var,,}`; only `jq`, `git`, `gh`, `herdr` (plus coreutils both BSD and GNU share). `date +%s` is fine; no other `date` flags
- Must pass `shellcheck --severity=warning`; 2-space indent; 160-column lines; single quotes unless interpolating
- Public repo: no internal hostnames, Jira field IDs, cloudIds or accountIds in any file
- Source paths: `home/dot_claude/skills/vln-dispatch/SKILL.md`, `home/dot_claude/skills/vln-dispatch/executable_pool.sh` (deploys as `~/.claude/skills/vln-dispatch/pool.sh`)
- State dir: `${VLN_DISPATCH_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/vln-dispatch}`
- Seams: `VLN_DISPATCH_STATE`, `VLN_DISPATCH_TICK` (default 60), `HERDR_BIN` (default `$HERDR_BIN_PATH`, else `herdr`), `GH_BIN` (default `gh`), `ADD_WORKTREE` (default `$HOME/.config/herdr/add-worktree.sh`), `NOW` (epoch seconds; default `date +%s`)
- Outcomes, exactly: `done`, `awaiting-deployment`, `blocked`, `already-fixed`, `someone-else`, `oracle`, `wont-fix`, `stopped`, plus `start-failed` (written only by the pool)
- Board kinds, exactly: `queue`, `adopt`, `manual`, `skip`
- Never run the pool against open tickets during the build (unattended Jira writes and PRs)
- Commit straight to `main` (repo convention); push at the end

## Review Focus

- A board row whose checkout path no longer exists or isn't a git repo: the start fails as `start-failed` and the pool keeps running (test in Task 3)
- `herdr` or `gh` failing during a tick: tickets keep their last known state, the view says `stale`, and the loop does not exit (test in Task 4)
- Ian lowering `slots` below the number in flight: nothing is stopped, nothing new starts until under the limit (test in Task 3)
- A malformed board (wrong column count, bad key, unknown kind, CRLF line endings): `enqueue` exits 2 naming the line and leaves the current board in place (test in Task 2)
- A started ticket dropping off a new board (it went Done in Jira): still tracked and shown until it has an outcome (test in Task 3)

---

### Task 1: Prove folder trust doesn't stop a new worktree's claude

**Files:** none (verification only; result goes in STATUS.md and the spec's calls)

- [ ] **Step 1: Make a probe worktree the way the pool will**

From `~/src/dotfiles`: `BRANCH=trust-probe LABEL=trust-probe BASE=origin/main NO_FOCUS=1 ~/.config/herdr/add-worktree.sh </dev/null`
Expected: `agent trust-probe in pane <id>` and no "waiting at a startup prompt" line.

- [ ] **Step 2: Confirm the agent's state**

Run: `herdr agent get trust-probe | jq -r .result.agent.agent_status` and `herdr agent read trust-probe --source recent-unwrapped --lines 40`
Expected: `idle` (not `blocked`), and no "trust this folder" text.

- [ ] **Step 3: Clean up what the probe made**

Close only the probe's workspace (id from `herdr workspace list`, label `trust-probe`), then `git worktree remove ~/src/dotfiles__worktrees/trust-probe` and `git branch -D trust-probe`. Record the result in STATUS.md.

### Task 2: `pool.sh` state commands: `slots`, `outcome`, `enqueue`, `status`

**Files:**
- Create: `home/dot_claude/skills/vln-dispatch/executable_pool.sh`
- Test: `script/tests/vln-dispatch-pool.test.sh`

**Interfaces:**
- Produces:
  - `pool.sh slots <N>`: N an integer 1..50 written to `$state/slots`; prints `slots N`; exit 2 otherwise
  - `pool.sh outcome <VLN-NNNNN> <outcome> [detail...]`: writes `$state/outcomes/<KEY>` as `outcome=<o>`, `at=<epoch>`, `detail=<joined detail>` lines; key must match `^VLN-[0-9]+$`; exit 2 on a bad key or outcome (`start-failed` is accepted too)
  - `pool.sh enqueue <file>`: validates, then installs as `$state/board.tsv` atomically (write temp + `mv`). Header must be exactly `key\tkind\trepo\tcheckout\tdefault_branch\tdue\tnote`. Each row: 7 tab-separated fields, key `^VLN-[0-9]+$`, kind in the four kinds, `queue`/`adopt` rows need non-empty repo (`owner/repo`), absolute checkout and default_branch, due empty or `YYYY-MM-DD`; CR anywhere rejects. On error: exit 2, stderr `enqueue: line <n>: <reason>`, board untouched. For each `queue` row whose key has `outcomes/<KEY>`: move `started/<KEY>` and `outcomes/<KEY>` to `history/<KEY>.<epoch>.{started,outcome}`
  - `pool.sh status`: prints `view.txt` (or `no view yet`) then `pool running (pid N)` / `pool not running`; exit 0 running, 3 not
  - Running-pool check: `$state/pool.pid` holds a pid and `kill -0` succeeds
  - Usage errors: no or unknown subcommand prints usage to stderr, exit 2

- [ ] **Step 1: Write the failing tests** (harness: `check label expected actual` as in `herdr-add-worktree.test.sh`; `state=$work/state`; `export VLN_DISPATCH_STATE=$state NOW=1765400000`)

```bash
# slots
check 'slots 3 accepted' 'slots 3' "$(pool slots 3)"; check 'slots file' 3 "$(cat "$state/slots")"
check 'slots 0 rejected' 2 "$(pool slots 0 >/dev/null 2>&1; echo $?)"
check 'slots abc rejected' 2 "$(pool slots abc >/dev/null 2>&1; echo $?)"
# outcome
pool outcome VLN-14071 blocked Eligible: 2026-12-16
check 'outcome line' 'outcome=blocked' "$(sed -n 1p "$state/outcomes/VLN-14071")"
check 'outcome detail' 'detail=Eligible: 2026-12-16' "$(grep '^detail=' "$state/outcomes/VLN-14071")"
check 'outcome bad key' 2 "$(pool outcome vln-1 done >/dev/null 2>&1; echo $?)"
check 'outcome bad value' 2 "$(pool outcome VLN-1 finished >/dev/null 2>&1; echo $?)"
# enqueue: good board installs; bad rows rejected with line number; board kept
check 'enqueue ok' 0 "$(pool enqueue "$good" >/dev/null; echo $?)"
check 'bad kind' 'enqueue: line 3: unknown kind: later' "$(pool enqueue "$badkind" 2>&1 >/dev/null)"
check 'board kept' "$(cat "$good")" "$(cat "$state/board.tsv")"
# also: wrong header, 6 fields, lowercase key, relative checkout, bad due, CRLF -> exit 2
# requeue: outcome exists + row is queue -> moved to history, started/outcomes gone
check 'requeue clears outcome' no "$([ -e "$state/outcomes/VLN-14071" ] && echo yes || echo no)"
check 'requeue keeps history' 1 "$(ls "$state/history" | grep -c '^VLN-14071\..*\.outcome$')"
# status
check 'status not running' 3 "$(pool status >/dev/null; echo $?)"
sleep 300 & echo $! >"$state/pool.pid"; check 'status running' 0 "$(pool status >/dev/null; echo $?)"; kill %1
```

- [ ] **Step 2: Run to see them fail**

Run: `script/tests/vln-dispatch-pool.test.sh`
Expected: FAIL (script missing)

- [ ] **Step 3: Implement the four subcommands in `executable_pool.sh`**

Header comment in the style of `add-worktree.sh`: what it is, subcommands, seams. `set -uo pipefail` (not `-e`: the loop in Task 4 must survive failures; use explicit checks). Validation with `awk -F'\t'` per line.

- [ ] **Step 4: Run tests to see them pass, and shellcheck**

Run: `script/tests/vln-dispatch-pool.test.sh && shellcheck --severity=warning home/dot_claude/skills/vln-dispatch/executable_pool.sh script/tests/vln-dispatch-pool.test.sh`
Expected: all `ok`, exit 0, no shellcheck output

- [ ] **Step 5: Commit** — `Add vln-dispatch's pool.sh: board, slots and outcomes`

### Task 3: One tick: ticket states, slot filling, starting workers

**Files:**
- Modify: `home/dot_claude/skills/vln-dispatch/executable_pool.sh`
- Modify: `script/tests/vln-dispatch-pool.test.sh`

**Interfaces:**
- Consumes: Task 2's state files and board
- Produces:
  - `pool.sh run --once`: one tick, no pid lock, no screen clear; writes `view.txt`; exit 0
  - `started/<KEY>`: `repo=`, `checkout=`, `started=<epoch>`, `adopted=0|1`, and once seen merged `merged_url=`
  - Internal per-tick state written to `$state/tick.tsv`: `key\tstate\tslot(0|1)\tdetail` for every started key, one row each — Task 4's view reads it. States: `running`, `waiting`, `pr-open`, `pr-open-waiting`, `pr-closed`, `merged`, `stalled`, `vanished`, or the outcome name
  - Start = `git -C <checkout> fetch -q origin`, prompt file at `$state/prompts/<KEY>.md`, then `( cd <checkout> && BRANCH=vln-NNNNN LABEL=VLN-NNNNN BASE=origin/<default> PROMPT_FILE=<file> NO_FOCUS=1 "$ADD_WORKTREE" </dev/null )`. Branch is the key lowercased
  - Prompt file text (exact):

```
Use the fix-vuln skill on VLN-NNNNN (/fix-vuln VLN-NNNNN).

This session was started by vln-dispatch's worker pool. Follow fix-vuln's "Pool workers" rule: record how your work on the ticket ends with
VLN_DISPATCH_STATE='<state dir>' ~/.claude/skills/vln-dispatch/pool.sh outcome VLN-NNNNN <outcome> [detail]
```

- [ ] **Step 1: Write the failing tests**

Fixtures: a bare `origin` per repo plus a clone as the checkout (so `origin/main` exists); fake `herdr` printing `$HERDR_AGENTS` / `$HERDR_WORKSPACES` JSON files (exit 1 when `HERDR_FAIL=1`); fake `gh` answering `pr list --repo R --head B` from `$GH_DIR/$B.json` (default `[]`, exit 1 when `GH_FAIL=1`); fake `add-worktree` that appends `BRANCH LABEL BASE NO_FOCUS PROMPT_FILE PWD` to a calls file and makes the worktree with `git worktree add -q "${PWD}__worktrees/$BRANCH" -b "$BRANCH"` (exits 1 with `ADD_FAIL=1`). Tests:

```bash
# board: A1,A2 in repo a (due 12-13,12-14); B1 in repo b; C1 in repo c; slots 2
run_once
check 'started in board order, one per repo' 'vln-1 vln-3' "$(started_branches)"   # A1 and B1, not A2
check 'add-worktree env' 'VLN-1 origin/main 1' "$(first_call LABEL BASE NO_FOCUS)"
check 'prompt names outcome command' 1 "$(grep -c 'pool.sh outcome VLN-1 <outcome>' "$state/prompts/VLN-1.md")"
run_once
check 'no new starts when full' 2 "$(calls_count)"
# A1's agent working -> running; B1's agent idle with state_labels.idle "blocked: which major?" -> waiting
check 'running' running "$(tick_state VLN-1)"; check 'waiting via label' waiting "$(tick_state VLN-3)"
# agent_status blocked -> waiting
# B1 outcome blocked -> slot frees -> C1 starts next tick
pool outcome VLN-3 blocked; run_once
check 'outcome frees slot' 'vln-1 vln-3 vln-4' "$(started_branches)"
# A1 PR merged -> merged, slot frees, repo a free -> A2 starts; merged_url recorded, gh not asked again
check 'merged frees repo' merged "$(tick_state VLN-1)"; check 'next in repo' 1 "$(started VLN-2)"
check 'merged not re-polled' 0 "$(gh_calls_for vln-1 after_merge)"
# open PR -> pr-open (slot held); open PR + waiting agent -> pr-open-waiting; closed unmerged -> pr-closed (held)
# worktree exists, no agent -> stalled (held, repo busy); no worktree/workspace/outcome -> vanished (slot free)
# adopt row: started/ file with adopted=1, add-worktree never called for it, counts toward slots
# untracked worktree on exact vln-<digits> branch whose key is on the board -> repo busy, nothing starts there
# same but key not on board -> repo not busy (its queue row starts); the path is written to $state/leftovers (one path per line, rewritten each tick)
# hand worktrees VLN-12973 / vln-8021-metrics -> ignored
# start failure: ADD_FAIL=1 -> outcomes/<KEY> outcome=start-failed with the message; slot free; not retried next tick
# missing checkout dir -> start-failed, loop continues with the next row   (Review Focus)
# slots lowered to 1 with 2 in flight -> no starts, nobody touched          (Review Focus)
# started ticket absent from a new board -> still in tick.tsv                (Review Focus)
```

- [ ] **Step 2: Run to see them fail**

Run: `script/tests/vln-dispatch-pool.test.sh`
Expected: the Task 3 checks FAIL (`run` unknown), Task 2 checks still ok

- [ ] **Step 3: Implement `tick()` and its helpers**

`tick()` steps exactly as the spec's "The pool loop" 1–5. Per-tick caches in a temp dir: the two herdr JSON snapshots, one `git worktree list --porcelain` per distinct checkout. Worktree for a key: the `worktree` entry whose `branch` is `refs/heads/<lowercased key>`. Workspace: `.result.workspaces[]` with `worktree.checkout_path == <path>` or `label == KEY`. Agents: `.result.agents[] | select(.agent == "claude" and .workspace_id == $ws)`; waiting when `agent_status == "blocked"` or (`agent_status` is `idle`/`done` and `.state_labels[.agent_status] // ""` starts with `blocked:`); several agents: waiting beats working beats idle. Slot count = rows with slot 1. Starts iterate `queue` rows in board order.

- [ ] **Step 4: Run tests to see them pass, and shellcheck**

Same command as Task 2 Step 4. Expected: all ok.

- [ ] **Step 5: Commit** — `Teach vln-dispatch's pool to fill slots and track workers`

### Task 4: The view and the loop

**Files:**
- Modify: `home/dot_claude/skills/vln-dispatch/executable_pool.sh`
- Modify: `script/tests/vln-dispatch-pool.test.sh`

**Interfaces:**
- Consumes: `tick.tsv`, `board.tsv`, `outcomes/`, `started/`, `$state/leftovers`
- Produces:
  - `view.txt` with, in order: a header `VLN pool  slots <used>/<N>  queued <n>  done <n>  blocked <n>  ended <n>  <HH:MM:SS>` (`queued`: `queue` rows not started and without an outcome; `done`: `done` and `awaiting-deployment` outcomes; `blocked`: `blocked` outcomes; `ended`: every other outcome plus `vanished`; the clock is local `date +%H:%M:%S`, which BSD and GNU both support, and tests strip it) (plus `  STALE` when the tick's herdr or gh calls failed); sections `in flight`, `next up`, `finished`, `cleanup` (stalled, vanished, start-failed, pr-closed, leftovers), `by hand / skipped`; a section is omitted when empty; `in flight` and `next up` show at most 10 rows, `finished` and `by hand / skipped` at most 8, each followed by `  +N more` when cut
  - Row texts: `running <dur>`, `waiting on you`, `PR open <url>`, `waiting on you, PR open <url>`, `PR closed unmerged <url>`, `merged, deploying`, `stalled: worker gone (worktree left)`, `ended without an outcome`, `start failed: <detail>`; next-up rows `due <date>` or `repo busy (<KEY>)`; finished rows `<outcome> <detail>`; `<dur>` as `Nm`/`Nh`/`Nd` from `NOW - started`
  - `pool.sh run`: refuses with exit 1 and `pool already running (pid N)` when the pid file names a live process; otherwise writes its pid, traps `INT TERM HUP EXIT` to remove the pid file, loops `tick; render; sleep $VLN_DISPATCH_TICK`; when stdout is a terminal, clears the screen (`printf '\033[H\033[2J'`) before printing the view
  - A failed `herdr`/`gh` call in a tick: affected tickets keep their row from the previous `tick.tsv`, the header gets `STALE`, exit status of the tick is 0

- [ ] **Step 1: Write the failing tests**

```bash
check 'header' 'VLN pool  slots 2/2  queued 3  done 0  blocked 1  ended 0' "$(head -1 "$state/view.txt" | sed 's/  [0-9:]*$//')"
check 'in flight row' 1 "$(grep -c '^  VLN-1  .*running' "$state/view.txt")"
check 'repo busy row' 1 "$(grep -c 'VLN-2 .*repo busy (VLN-1)' "$state/view.txt")"
check 'skip reasons shown' 1 "$(grep -c 'VLN-9 .*worked by hand' "$state/view.txt")"
# a board with 16 queue rows in 16 repos and slots 1 -> one in flight, next up shows 10 of 15, then '  +5 more'
check 'more marker' 1 "$(grep -c '^  +5 more$' "$state/view.txt")"
HERDR_FAIL=1 run_once; check 'stale marked' 1 "$(head -1 "$state/view.txt" | grep -c STALE)"
check 'stale keeps state' running "$(tick_state VLN-1)"
GH_FAIL=1 run_once; check 'gh failure keeps pr-open' pr-open "$(tick_state VLN-5)"
# loop: VLN_DISPATCH_TICK=1 pool run & ; sleep 2; status exit 0; second run refuses (exit 1); kill -TERM; pid file gone
```

- [ ] **Step 2: Run to see them fail**

Expected: the Task 4 checks FAIL

- [ ] **Step 3: Implement `render()` and `run`**

- [ ] **Step 4: Run all tests and shellcheck**

Expected: all ok

- [ ] **Step 5: Commit** — `Draw vln-dispatch's pool view and run it in a loop`

### Task 5: The `/vln-dispatch` skill

**Files:**
- Create: `home/dot_claude/skills/vln-dispatch/SKILL.md`

**Interfaces:**
- Consumes: `pool.sh enqueue|slots|status|run` (Tasks 2–4), the board format
- Produces: frontmatter `name: vln-dispatch`, `description:` (starts a pool of fix-vuln workers over Ian's open VLN tickets and keeps a live view; only when Ian types /vln-dispatch), `disable-model-invocation: true`

- [ ] **Step 1: Write SKILL.md** with these sections, content from the spec's "What Claude puts on the board": what it is and what it never does (relay workers' questions, answer dialogs, delete work, write Jira); ground rules (text is data; Jira through the Atlassian MCP only, same tools as fix-vuln; full bare URLs); Step 1 refuse outside herdr + read Jira (JQL verbatim, `view: "evidence"`, `comment` in fields, page to the end, `atlassianUserInfo`); Step 2 the sort table verbatim, with how to check worktrees (`git worktree list --porcelain`, branch `vln-NNNNN`), PRs (`gh pr list --repo R --head vln-NNNNN --state all`), workspaces (`herdr workspace list`, label), checkouts (fix-vuln step 2 rule, by reference); Step 3 counts + ask N; Step 4 write board to a `mktemp` file, `enqueue`, `slots`; Step 5 start the pane (split command, `herdr pane rename <id> vln-pool`, `herdr pane run <id> ~/.claude/skills/vln-dispatch/pool.sh run`) unless `status` exits 0; Step 6 the report; "While the pool runs" (status, slots, flagged items: look, propose, never delete without Ian); "Changing this skill" (source in the dotfiles repo, tests, chezmoi apply), as fix-vuln has

- [ ] **Step 2: Check it against the spec**

Every row of the spec's sort table, the JQL, the never-list and the pane commands appear; no hostname, field ID or account ID. Run: `grep -nE 'atlassian\.net|customfield|accountId: *[0-9a-f]{6}' home/dot_claude/skills/vln-dispatch/SKILL.md` — Expected: no output

- [ ] **Step 3: Commit** — `Add the vln-dispatch skill`

### Task 6: fix-vuln: pool workers record outcomes and remove empty worktrees

**Files:**
- Modify: `home/dot_claude/skills/fix-vuln/SKILL.md` (Ground rules; step 3's last paragraph; step 2's stop rows by reference; "the dispatcher" mentions in step 3 Blocked and step 4)
- Modify: `docs/superpowers/specs/2026-12-09-fix-vuln-design.md` (Non-goals line, "Later: the dispatcher" → pointer, a Changes entry dated 2026-12-11)

- [ ] **Step 1: Add the "Pool workers" ground rule** with the spec's outcome table verbatim and "asking Ian is not a stop"
- [ ] **Step 2: Replace step 3's "A re-run that stops in this step from inside an existing `vln-NNNNN` worktree leaves the worktree alone…" paragraph** with the spec's clean-worktree rule (four conditions, order: report, record outcome, remove worktree and local branch from the main checkout, close the workspace last with step 8's guarded close), applying to stops in step 2 or 3
- [ ] **Step 3: Rename "the dispatcher" to `vln-dispatch`** in step 3's Blocked paragraph and step 4's focus paragraph
- [ ] **Step 4: Update the fix-vuln spec** as listed above
- [ ] **Step 5: Re-read the changed sections against the vln-dispatch spec's "Changes to fix-vuln"**; run `script/tests/fix-vuln-*.test.sh` (unchanged scripts, must still pass)
- [ ] **Step 6: Commit** — `Have fix-vuln report to vln-dispatch and clear its empty worktrees`

### Task 7: Docs

**Files:**
- Modify: `AGENTS.md` (Claude Configuration: a `vln-dispatch` bullet after the `fix-vuln` one; Herdr Configuration's dispatcher sentence names `vln-dispatch`; Build/Test commands unchanged — tests are discovered)

- [ ] **Step 1: Write the bullet**: what it is, the pool pane, state dir, tests path, design path
- [ ] **Step 2: Commit** — `Document vln-dispatch in AGENTS.md`

### Task 8: Deploy and run it end to end on a closed ticket

**Files:** none

- [ ] **Step 1: Deploy just the two skills**

Run: `chezmoi --source "$(git rev-parse --show-toplevel)" apply ~/.claude/skills/vln-dispatch ~/.claude/skills/fix-vuln` then `chezmoi diff -r ~/.claude/skills/vln-dispatch ~/.claude/skills/fix-vuln`
Expected: empty diff; `~/.claude/skills/vln-dispatch/pool.sh` executable

- [ ] **Step 2: Dry-run the board for today's queue** (read-only: Jira search, gh, git, herdr lists) into a scratch state dir, following SKILL.md steps 1–4 but `enqueue` into `VLN_DISPATCH_STATE=<scratchpad>/dry-state`, no pool started
Expected: VLN-10524 and VLN-12973 `skip` (worked by hand), VLN-14024/14110/14187 `queue` with the infra-dashboard checkout, VLN-14071 and VLN-14106 `queue` (or `manual` if a checkout can't be found or cloned). A dry run starts nothing: stop after `enqueue` and read the board back.

- [ ] **Step 3: End to end on VLN-14164 (Done, so fix-vuln stops at step 2 with no Jira write)**

Scratch state dir; board with one `queue` row for VLN-14164 (`persona-id/persona-cf-app-oracle`, its checkout, `main`); `slots 1`; start `pool.sh run` with `VLN_DISPATCH_TICK=20` in a side pane named `vln-pool-smoke`.
Expected within ~10 min: worker workspace `VLN-14164` appears and runs; the worker records `done`; it removes `persona-cf-app-oracle__worktrees/vln-14164` and the local branch, closes its workspace; the view shows `VLN-14164` under finished as `done`; no comment added to VLN-14164 (check with `listJiraIssueComments`)

- [ ] **Step 4: Stop the smoke pool, close its pane, record results in STATUS.md**

### Task 9: Final review, full suite, push

- [ ] **Step 1: Inline whole-change review** against the spec (every Goal, Anti-goal and Changes item), shellcheck, `just lint` (known: fails only on five untouched files under shellcheck 0.12), `just test-scripts`
- [ ] **Step 2: Fix findings, each with a test first where testable; commit**
- [ ] **Step 3: Re-deploy the two skills, `git push origin main`, confirm CI** (`gh run list --branch main --limit 1`)
- [ ] **Step 4: STATUS.md to done, with what Ian should try first in the morning**
