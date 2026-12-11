# vln-dispatch: a pool of fix-vuln workers

**Date:** 2026-12-11
**Size:** project (a global skill, a pool script and its tests, two small
changes to `fix-vuln`)

## Intent

Ian is assigned a steady and sometimes very large queue of VLN Jira tickets
(86 open on 2026-11-17). `fix-vuln` works one ticket from To Do to Done in its
own herdr workspace. He wants the routine queue cleared with as little of his
attention as possible: one command that starts `fix-vuln` workers across his
open tickets, keeps a bounded number of them running until the queue is empty,
and shows where every one of them is at a glance.

He does not want the dispatcher to relay the workers' questions. Bubbling a lot
of dissimilar work into one coordinating agent's stream is confusing when he
isn't paying close attention. Each worker's questions stay in its own
workspace, where he checks in on it himself; the herdr sidebar already labels a
worker that is waiting on him.

This is the "board dispatcher" that the fix-vuln design
(`docs/superpowers/specs/2026-12-09-fix-vuln-design.md`, "Later: the
dispatcher") left for its own design.

## Goals

- `/vln-dispatch`, typed by Ian, reads his open VLN tickets, decides which need
  a worker, asks him how many to run in parallel, and starts that many
- As workers wrap up, new ones start, until the queue is empty. A worker holds
  its slot until its PR merges, or until it stops without one
- One live worker per repo: a repo's next ticket starts only after the previous
  ticket's PR has merged, so it branches from a lockfile that already has the
  earlier fix and PRs never conflict with each other
- An at-a-glance view, always on screen in a herdr pane, with one line per
  ticket: queued, running, waiting on Ian, PR open, merged and deploying, or how
  it ended (Done, Awaiting Deployment, Blocked, already fixed, someone else's
  PR, stopped)
- Monitoring and cleanup the workers can't do for themselves: notice a worker
  whose claude died or whose workspace was closed, and flag it
- Running it again tops up the queue with new tickets and picks up Blocked
  tickets whose `Eligible:` date has passed. It never starts a second pool

## Non-goals

- Relaying, summarising or batching the workers' questions (Ian's call)
- Answering any worker's question or approval dialog
- One PR covering several tickets in the same repo. That was how Ian cleared
  November by hand and saves the most reviews in a deluge, but it needs a
  `fix-vuln` redesign (per-ticket status inside one PR, a group member that
  needs a plan or turns out Blocked). A later upgrade
- Running on a schedule or unattended. Ian runs it by hand when he wants a pass
- Tickets assigned to anyone else, including Oracle

## Anti-goals

- More than one worker on a repo at a time, or more workers than the slots
  Ian chose
- Starting a worker on a ticket someone is already working: Oracle, a
  teammate's PR, a ticket Ian is working by hand (In Progress or Awaiting
  Deployment with no `fix-vuln` worktree or PR), or a ticket with a live
  `vln-NNNNN` worktree
- Deleting a worktree, branch or workspace that might hold work. The pool
  flags; only a worker (on its own clean worktree, below) or Ian deletes
- A Jira token on disk, or Jira writes from the dispatcher. The dispatcher
  only reads Jira; every Jira write stays in `fix-vuln`
- Internal hostnames, Jira field IDs or other work-specific config in this
  public repo

## Constraints

- **Jira only through the Atlassian MCP**, so only Claude can read it. Scripts
  never see Jira.
- **herdr required.** The skill refuses outside herdr (`HERDR_ENV` not 1), as
  the coordinator skill does.
- **Public repo, global skill, deployed by chezmoi.** Source in
  `home/dot_claude/skills/vln-dispatch/`, deployed to
  `~/.claude/skills/vln-dispatch/`. The script carries the `executable_`
  prefix, so `just lint` picks it up through
  `home/dot_claude/skills/*/executable_*.sh`.
- **Scripts run on macOS and Linux**, bash 3.2 compatible (no `mapfile`, no
  associative arrays, no `${var,,}`), needing only `jq`, `git`, `gh` and
  `herdr`. Date arithmetic in `jq`, not `date`.
- **Model invocation disabled** (`disable-model-invocation: true`). Starting a
  pool of workers that each write to Jira and open PRs happens only when Ian
  types `/vln-dispatch` (my call).
- **A Claude session can't keep a loop running for days** without paying for
  every wake and growing its context, and Ian talking to it interrupts the
  loop. The pool loop is therefore a script, not Claude.

## Approaches

1. **Claude seeds a queue; a script runs the pool in a side pane** (chosen by
   Ian). Claude does what needs Jira or judgement once per run: reads the
   tickets, sorts them, resolves each repo's checkout, asks for the slot
   count. A bash script does the bookkeeping every minute: reads herdr, git and
   `gh`, fills free slots, redraws the view. It survives the Claude session
   ending and is tested against fakes like the herdr scripts. It can't read
   Jira, so workers record how they ended in a small ledger.
2. **Claude runs the pool, woken by a waiter script** (the `watch-pr`
   pattern). Exact Jira-aware view and no ledger, but one Claude session must
   stay alive for days, paying tokens on every event, and the view is whatever
   Claude last printed.
3. **The coordinator skill's in-turn wait loop.** Dropped: a turn that has to
   last days breaks whenever Ian talks to it.

## Design

### Pieces

| Piece | What it does |
| --- | --- |
| `SKILL.md` | The `/vln-dispatch` flow: Jira read, sorting, checkout resolution, asks for the slot count, hands the board to the pool, starts the pool pane, reports |
| `pool.sh` | `enqueue`, `slots`, `run`, `outcome`, `status`: the pool's state, its loop and its view |
| `fix-vuln` | Records how a pool worker ended (`pool.sh outcome`), and removes its own worktree when it stops early with nothing in it |

### State

`${VLN_DISPATCH_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/vln-dispatch}`,
machine-local, never in the repo:

- `board.tsv`: the latest board from Claude (below)
- `slots`: the parallelism, one integer
- `started/VLN-NNNNN`: one file per ticket the pool started or adopted (repo,
  checkout, worktree path, start time; later the merge time and PR URL once
  seen merged, so a merged PR isn't polled again)
- `outcomes/VLN-NNNNN`: how a worker ended, written by `pool.sh outcome`
- `prompts/VLN-NNNNN.md`: the worker's prompt file (kept, not in `$TMPDIR`, so
  it outlives a reboot while its workspace is still open)
- `view.txt`: the last rendered view, for `status` and for Claude
- `pool.pid`: the running pool's pid

### The board (`board.tsv`)

One row per open ticket, tab-separated, header line first:

`key  kind  repo  checkout  default_branch  due  note`

- `kind` is `queue` (start a worker), `adopt` (a `fix-vuln` worker already owns
  it: track it, don't start it), `manual` (needs Ian by hand: several repos or
  none, or a repo with no checkout) or `skip`, with the reason in `note`
- `repo` is `owner/repo`; `checkout` the main checkout's absolute path;
  `default_branch` from `gh repo view`; `due` is `YYYY-MM-DD` or empty
- Rows are in the order to start them: due date ascending (no due date last),
  then key

`pool.sh enqueue <file>` validates the file and installs it as the board.
A ticket that has an outcome and comes back as `queue` (a Blocked ticket now
eligible) has its old `started/` and `outcomes/` files moved to `history/`, so
the pool can start it again. Nothing else ever clears an outcome.

### What Claude puts on the board (SKILL.md)

1. Refuse outside herdr. Get the cloudId, then search
   `project = VLN AND assignee = currentUser() AND statusCategory != Done
   ORDER BY duedate ASC` with `view: "evidence"` and
   `fields: ["*all", "comment"]` (the dry run showed `*all` alone drops the
   comments and named fields drop `Repository`), paging to the end. Get Ian's accountId (`atlassianUserInfo`) for comment
   authorship, as `fix-vuln` does.
2. Sort each ticket; the first matching row wins:

   | Ticket | kind |
   | --- | --- |
   | Carries `oracle-dep-bump` | `skip` (Oracle owns it) |
   | Its latest `Oracle factory request:` comment from Persona Oracle is under 7 days old and is not `Deployed — done` or `Answer confirmed` | `skip` (Oracle request: its state and date) |
   | Has a `vln-NNNNN` worktree in its repo's checkout, or a PR from branch `vln-NNNNN` | `adopt` |
   | In Progress or Awaiting Deployment | `skip` (the status, worked outside the pool) |
   | Blocked with a `fix-vuln: blocked` comment from Ian's account whose `Eligible:` date is after today | `skip` (blocked until that date) |
   | Blocked with no `fix-vuln: blocked` comment from Ian's account | `skip` (blocked by hand) |
   | To Do with a `fix-vuln: already fixed` comment from Ian's account | `skip` (already fixed: Ian closes it) |
   | Has a herdr workspace labelled `VLN-NNNNN`, or a hand-made `VLN-NNNNN*` worktree | `skip` (worked by hand) |
   | `Repository` names several repos or none | `manual` |
   | Its repo has no checkout and none from the same org to clone beside | `manual` |
   | Anything else (To Do; Blocked past its `Eligible:` date or with none) | `queue` |

   Comment authorship is checked by accountId, never by the `(via Claude)`
   suffix, which anyone can type. The checkout is found and, where
   `fix-vuln`'s step 2 rule allows, cloned exactly as that step says, then
   fetched.
3. Show Ian the counts (to start, adopted, by hand, skipped by reason) and ask
   how many workers to run at once, suggesting the current setting or 4. With
   nothing to start and nothing in flight, say so and stop.
4. Write the board to a temp file, `pool.sh enqueue` it, `pool.sh slots N`.
5. If no pool is running (`pool.sh status` says so), split a pane beside its own
   (`--no-focus`, direction by layout as the herdr skill says), name it
   `vln-pool`, and `pane run` `~/.claude/skills/vln-dispatch/pool.sh run` in it.
   A running pool picks up the new board on its next tick.
6. Report in a few lines: what will start first, the `manual` and `skip`
   tickets with their reasons and full Jira URLs, and where the pool pane is.

Claude then stays available in that pane for Ian: `pool.sh status` for the
view, `pool.sh slots N` to change the parallelism, and, when the view flags a
stalled or vanished worker, looking into it and proposing a fix. It never
deletes a worktree, branch or workspace without Ian saying so.

### The pool loop (`pool.sh run`)

Refuses if `pool.pid` names a live process; a stale pid is taken over. Then,
every `VLN_DISPATCH_TICK` seconds (default 60):

1. Read `slots`, `board.tsv`, `started/` and `outcomes/`. Make a `started/`
   file for every `adopt` row that has none.
2. One `herdr agent list` and one `herdr workspace list`.
3. Work out each started ticket's state, first match wins:

   | Seen | State | Holds a slot |
   | --- | --- | --- |
   | An outcome | that outcome | no |
   | Its `vln-NNNNN` PR merged (`gh pr list --head vln-NNNNN --state all`) | merged, deploying | no |
   | Its PR open, and its agent waiting on Ian | waiting on you, PR open | yes |
   | Its PR open | PR open | yes |
   | Its PR closed unmerged | PR closed (worker asks Ian) | yes |
   | An agent in its workspace, waiting on Ian | waiting on you | yes |
   | An agent in its workspace | running | yes |
   | Its worktree exists, no agent | stalled: worker gone | yes |
   | No worktree, no workspace, no outcome | ended without an outcome | no |

   A ticket's worktree is the one `git -C <checkout> worktree list
   --porcelain` shows on branch `vln-NNNNN` (adopted worktrees need not sit
   where `add-worktree.sh` puts them). A worker is found through the herdr
   workspace whose `worktree.checkout_path` is that path, or whose label is
   `VLN-NNNNN`, and the claude agents whose `workspace_id` matches; with
   several, any waiting on Ian wins, then any working. It is waiting on
   Ian when its `agent_status` is `blocked` (an approval or question dialog),
   or when it is `idle` or `done` and its `state_labels` entry for that status
   starts with `blocked:` (the herdr-status hook's label for a STATUS.md in
   `State: blocked`). A merged PR is recorded in its `started/` file and not
   polled again.
4. A repo is busy while any of its tickets holds a slot, or while its checkout
   has a worktree on a branch named exactly `vln-<digits>` (fix-vuln's naming)
   that the pool doesn't track and whose ticket is on the board (an open
   ticket). Such a worktree whose ticket is not on the board is a leftover: the
   view lists it under cleanup and it does not make the repo busy. Ian's
   hand-made worktrees (`VLN-12973`, `vln-8021-metrics`) match neither and are
   ignored.
5. Start `queue` rows in board order, skipping started tickets and busy repos,
   until the slots are full. A start: `git -C <checkout> fetch origin`, write
   the prompt file, then from the checkout run
   `BRANCH=vln-NNNNN LABEL=VLN-NNNNN BASE=origin/<default> PROMPT_FILE=<file> NO_FOCUS=1 ~/.config/herdr/add-worktree.sh </dev/null`.
   On success write `started/VLN-NNNNN`. On failure write the outcome
   `start-failed` with the error; it is not retried until Claude re-queues it.
6. Write `view.txt` and redraw the pane.

Ctrl-C stops the loop; the workers carry on, and the next `/vln-dispatch` (or
`pool.sh run`) picks everything up again from the state files, herdr and
GitHub.

The prompt file says: use the fix-vuln skill on the ticket
(`/fix-vuln VLN-NNNNN`); this session was started by vln-dispatch; record how
it ends with `VLN_DISPATCH_STATE=<state dir> ~/.claude/skills/vln-dispatch/pool.sh
outcome VLN-NNNNN <outcome> [detail]`, as fix-vuln's pool rule says. The state
dir is spelled out so a pool run with a non-default state dir still gets its
outcomes.

A ticket the pool saw merged stays "merged, deploying" until its worker records
`done` or `awaiting-deployment`. When the worker left it in Awaiting
Deployment (no deploy soon), the view says so; finishing it needs
`/fix-vuln VLN-NNNNN` again after the deploy, which the pool does not do in
this version. Neither holds a slot.

**Robustness.** The loop never exits on a failed `gh`, `herdr` or `git` call:
that ticket keeps its last known state, the view marks it stale, and the next
tick tries again. Only Ctrl-C (or any other signal) ends it, and it removes
its pid file on the way out.

**`pool.sh status`** prints `view.txt` and whether a pool is running; it exits
0 when one is running and 3 when none is.

### The view

Fits a pane about 40 lines tall; long sections end with `+N more`.

```
VLN pool  slots 3/4  queued 41  done 12  blocked 4  ended 2      14:02:10
in flight
  VLN-14024  persona-infra-dashboard  running              2h
  VLN-14071  workstations             waiting on you       35m
  VLN-13990  persona-web              PR open  https://github.com/persona-id/persona-web/pull/123
  VLN-13800  persona-cli              merged, deploying
  VLN-13755  persona-kubernetes       stalled: worker gone (worktree left)
next up
  VLN-14110  persona-infra-dashboard  repo busy (VLN-14024)
  VLN-14106  rails-tutorial           due 2026-12-14
  +38 more
finished
  VLN-13700  Done   VLN-13650  Blocked until 2026-12-16   VLN-13610  already fixed
by hand / skipped
  VLN-12973  worked by hand   VLN-10524  worked by hand   VLN-14200  several repos
```

### `pool.sh outcome VLN-NNNNN <outcome> [detail]`

Outcomes: `done`, `awaiting-deployment`, `blocked`, `already-fixed`,
`someone-else`, `oracle`, `wont-fix`, `stopped`. `detail` is free text (an
`Eligible:` date, a PR URL, why it stopped). An unknown outcome or key exits 2.
Writing an outcome is idempotent; the latest one wins.

### Changes to fix-vuln

1. **Pool workers record how they end.** A new ground rule: when the prompt
   file says vln-dispatch started this session, run `pool.sh outcome` at every
   stop that ends this session's work on the ticket:

   | Where fix-vuln stops | Outcome |
   | --- | --- |
   | Step 2: Done or Wont Fix | `done` / `wont-fix` |
   | Step 2: Awaiting Deployment with no `vln-NNNNN` PR | `someone-else` |
   | Step 3.1: Oracle owns it | `oracle` |
   | Step 3.2: someone else's PR | `someone-else`, with its URL |
   | Step 3.3: already fixed | `already-fixed` |
   | Step 3: Blocked, or step 6's age check makes it Blocked | `blocked`, with the `Eligible:` date if any |
   | Step 8: Done | `done` |
   | Step 8: left in Awaiting Deployment | `awaiting-deployment` |
   | Step 7: Wont Fix | `wont-fix` |
   | Any stop that hands the ticket back to Ian without a PR (fetch failure, a diverged branch, Ian says stop) | `stopped`, with why |

   Asking Ian a question is not a stop: the worker waits in its workspace.
2. **A worker removes its own empty worktree.** Today a run that stops in step
   2 or 3 inside a `vln-NNNNN` worktree leaves the worktree alone. With the
   pool starting workers in bulk, the empty ones would pile up. New rule: when
   it stops there and the worktree is clean (`git status --porcelain` empty),
   has no commits ahead of `origin/<default>`, its branch is not on `origin`
   (`git ls-remote --heads origin vln-NNNNN` empty), and STATUS.md has no
   `Ian decided:` lines, it reports, records the outcome, removes the worktree
   and its local branch from the main checkout, and closes its workspace last,
   as step 8 does. Otherwise it leaves everything and tells Ian, as today.
3. The skill's mentions of "the dispatcher" name `vln-dispatch`.

### Tests

`script/tests/vln-dispatch-pool.test.sh` drives `pool.sh` against fakes, in
the style of the herdr script tests: `HERDR_BIN` (agent and workspace lists
from fixture JSON), `GH_BIN` (PR state per branch), `ADD_WORKTREE` (records its
environment, can fail), real throwaway git repos for checkouts and worktrees,
`VLN_DISPATCH_STATE` in a temp dir, and a single-tick mode (`run --once`).
Covered: slot filling up to N in board order; one worker per repo, and a busy
repo's next ticket starting once the PR merges; a slot freed by an outcome;
an untracked `vln-*` worktree making a repo busy; adopt rows tracked but never
started; stalled and vanished workers; waiting-on-you from `blocked` and from
the `blocked:` state label; start failure recorded and not retried;
`enqueue` validation and re-queueing an ended ticket; `slots` and `outcome`
argument checks; the pid lock; the view's sections and `+N more`.

## Calls I made

- The name `vln-dispatch`, and model invocation disabled
- Multi-repo and no-repo tickets go to `manual` rather than to a pooled
  planner: `fix-vuln` plans those in the session that invoked it, which would
  be the dispatcher's own stream, and Ian wants questions kept out of it.
  Rare, and they need Ian anyway
- A stalled worker (worktree, no claude) keeps its slot and its repo busy: its
  worktree may hold work, and freeing the slot would start a second worker
  beside it. The view flags it for Ian
- A failed start is not retried until the next `/vln-dispatch`, so a broken
  repo can't loop
- Only exact `vln-<digits>` worktrees count as fix-vuln's, and a leftover one
  (its ticket closed) is flagged rather than blocking its repo: Ian has old
  lowercase hand-made worktrees (`vln-8021` in persona-ci-runners) that would
  otherwise block a repo forever
- Tickets left in Awaiting Deployment after a merge are shown, not re-run: the
  pool never starts a second session on a ticket whose PR has merged
- Tick of 60 seconds. With N in flight that is about N `gh` calls a minute,
  far under GitHub's rate limit
- Folder trust is very likely a non-issue: `~/src` and every main checkout are
  trusted and Claude keeps worktree settings under the main checkout. If a
  worker does stop at the trust prompt, herdr reports it `blocked` and the
  view shows "waiting on you", so the design doesn't depend on it. Verified
  during the build
- A ticket with a recent unfinished Oracle factory request is skipped
  (added in the final review). The build's dry run found Oracle working
  tickets assigned to Ian, saying so only in comments: VLN-14071 got Oracle's
  PR two days after its `Building.` comment, while VLN-14110 and VLN-14187 sat
  at `Building.` with no PR yet, so a worker would have raced Oracle to a
  second PR. Many requests sit at `Building.` for weeks with nothing after,
  so the window is 7 days, after which the ticket is queued and `fix-vuln`'s
  step 3.2 still stops on any PR Oracle opened
- A `stopped` worker whose PR is still open holds its slot and keeps its repo
  busy (so the repo's next ticket can't open a conflicting PR), and the view
  lists it under in flight as waiting on Ian, not under finished

## Left to the builder

- The exact `started/` and `outcomes/` file formats, the view's column widths
  and how it redraws, the tick's error handling (a failed `gh` or `herdr` call
  keeps the last known state for that ticket and marks the view stale)
- How `pool.sh` finds `add-worktree.sh` (`ADD_WORKTREE`, default
  `~/.config/herdr/add-worktree.sh`)
