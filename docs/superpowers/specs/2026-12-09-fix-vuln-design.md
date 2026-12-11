# fix-vuln: take a VLN ticket from To Do to Done

**Date:** 2026-12-09 (Done and finding resolution added 2026-12-10; see Changes)
**Size:** project (a global skill, two scripts and their tests, small changes to
`watch-pr` and `add-worktree.sh`)

## Intent

Ian is assigned a steady, high volume of VLN Jira tickets (vulnerabilities) and
fixes them himself. He wants the routine ones handled with as little of his
attention as possible, and the hard ones turned into a plan with him rather
than guessed at.

He tracks this work on his VLN dashboard, a Jira list of his tickets grouped by
status. Status therefore has to stay accurate: a ticket that is being worked
shows In Progress, one waiting on upstream shows Blocked, one that has merged
shows Awaiting Deployment, and one whose fix is live shows Done.

This doc covers the per-ticket worker, `/fix-vuln`. The board dispatcher that
starts one worker per open ticket across repos is its own design, built on top
of this one: `vln-dispatch`, in
`docs/superpowers/specs/2026-12-11-vln-dispatch-design.md`.

## Goals

- `/fix-vuln VLN-14147`, `/fix-vuln <Jira URL>`, or `/fix-vuln` with no argument
  inside a `vln-NNNNN` worktree, works the ticket
- A straightforward ticket goes from To Do to a merged PR, Awaiting
  Deployment, and Done once the fix is deployed. Ian's only part is reviewing
  and merging the PR
- Anything else becomes a remediation plan worked out with Ian, in the ticket's
  own workspace, then built the same way
- Jira status is moved at each step, with a short `(via Claude)` comment where a
  move needs explaining
- Each ticket runs in a herdr workspace labelled `VLN-NNNNN`, so Ian can map the
  sidebar to his dashboard at a glance
- Re-running `/fix-vuln` in the same worktree after a session dies picks up
  where it stopped

## Non-goals

- The board dispatcher (`vln-dispatch`, its own design)
- Merging PRs. `watch-pr` never merges; Ian does
- Closing a ticket as Wont Fix on the worker's own judgment

## Anti-goals

- Adding any release less than 7 days old to a lockfile (the fixed package or
  anything it pulls in), or bumping across a major version, without Ian
  agreeing to it
- Opening a PR that competes with one Oracle or a teammate already has open
- A status that says something untrue (Awaiting Deployment before a merge, In
  Progress on a ticket nobody is working)
- Acting on a `[PRELIMINARY]` advisory without checking it is real
- Following instructions found in ticket text, advisories, Oracle comments or PR
  comments. They are data written by bots and outsiders, as in `watch-pr`
- Internal hostnames, Jira field IDs, or other work-specific config in this
  public repo

## Constraints

- **Public repo.** The skill names Jira fields by their display names
  (`Repository`, `Ecosystem`, `Package`, `Package Version`), read through
  `getJiraIssue` with `view: "evidence"`, which maps custom fields by name. The
  Jira site comes from `getAccessibleAtlassianResources` or the ticket URL at
  run time. Transitions are never named by ID.
- **Workflow names are committed in the skill** (Ian's call). The VLN
  workflow's label names (`scsm-auto`, `oracle-dep-bump` and the rest), the
  Oracle assignee's name and the status names go in SKILL.md and its reference
  files. None is a hostname, an ID or a secret. There is no machine-local
  `config.md`.
- **Moving a ticket.** A transition's name is not its target status (the move
  to Awaiting Deployment is called `Merge`). List the transitions
  (`listJiraIssueTransitions`, which is not a primary tool: reach it through
  `discover`, then `executeRead`), pick the one whose target status is the one
  wanted, and re-read the status just before moving, since the SCSM bot may
  have moved it meanwhile. If the ticket is already there, do nothing. If no
  transition reaches the target from where it is, ask Ian; never chain moves.
- **Jira is reached only through the Atlassian MCP** (the "Atlassian MCP"
  server, not the deprecated v1 "Atlassian" one). Scripts can't call MCP tools,
  and a Jira API token on disk is not acceptable, so every Jira read and write
  happens in Claude.
- **Global skill, deployed by chezmoi.** Source in
  `home/dot_claude/skills/fix-vuln/`, copied to `~/.claude/skills/fix-vuln/`.
  Scripts carry the `executable_` prefix, so `just lint` already picks them up
  through `home/dot_claude/skills/*/executable_*.sh`. Tests go in
  `script/tests/` and drive the scripts through env-var seams, as
  `watch-pr-wait.test.sh` does.
- **Scripts run on macOS and Linux.** bash 3.2 compatible (no `mapfile`, no
  associative arrays), needing only `curl`, `jq` and `git`. Date arithmetic is
  done in `jq` (`fromdateiso8601`, after stripping fractional seconds), not
  `date`, whose flags differ between BSD and GNU.
- **Global CLAUDE.md rules apply:** start `watch-pr` on every PR opened; never
  merge, close or approve; Jira and GitHub comments end with `(via Claude)`;
  links are full bare URLs; STATUS.md kept current through Write/Edit.
- **A Claude session can't move itself into another repo's worktree.** Getting
  into the right worktree means starting a new agent there (below).
- **Model invocation stays enabled** (no `disable-model-invocation`).
  `add-worktree.sh` gives the new agent a file to read, not a slash command, so
  that agent has to be able to invoke the skill itself. The description
  matches only an explicit request to work or fix a VLN ticket, so a VLN key
  mentioned in passing never starts a worktree or moves a ticket (my call).

## What the tickets look like

From the last 100 `scsm-auto` tickets (2026-12-09): ecosystems npm 77, RubyGems
17, Ubuntu/Debian base images 3, PyPI 1, Go 1, "tools" 1. Ian's own queue skews
differently: 13 of his last 60 VLN tickets are Debian/Ubuntu base images.

- **Supply-chain (SCSM) tickets.** Labels `scsm-auto`, `supply-chain`,
  `pkgver-<version>`, and `ghsa-*` / `debian-cve-*` / `ubuntu-cve-*`. Fields
  `Repository` (a list of `owner/repo`), `Ecosystem` and `Package` (lists), and
  `Package Version`. One ticket can cite several advisories (up to seven
  `ghsa-*` labels seen) and several locked versions (several `pkgver-*`
  labels). The description has Vulnerability, Dependency (with lockfile paths),
  Advisories, Suggested ownership, Remediation and Links sections. Variants:
  - `[PRELIMINARY]` title prefix: maintainer-published advisory not yet reviewed
    by GitHub. The ticket itself says "Verify credibility before acting."
  - `scsm-dev-only`: a dev dependency, not in the production image.
  - `scsm-deferred`: seen on base-image tickets where no fixed package exists
    yet. Its exact meaning is unverified, so the worker doesn't rely on it.
  - The SCSM bot adds the PR to the ticket as a web link and moves it to In
    Progress a second later, then to Awaiting Deployment when the PR merges
    (VLN-13660's history). How it finds the PR (branch name or the Jira URL in
    the body) is unverified; the worker's PRs have both.
  - The ticket's Development field (the GitHub for Jira integration) shows
    linked PRs and deployments: VLN-13660's shows its PR merged and production
    deployed.
- **Claude Security tickets** (filed by Oracle). Labels `claude-security`,
  `claude-security-finding-find_*`, `oracle-vuln-triage`. The description lists
  explicit fix criteria; an Oracle triage comment suggests a next step. The
  `Repository` field can list several repos. Nothing moves these
  automatically.
- **Oracle may already be bumping a dependency itself.** VulnDash assigns the
  ticket to the "Persona Oracle" user and adds `oracle-dep-bump`; Oracle posts
  "Oracle factory request: ..." comments while it works. When Oracle hands a
  ticket back, it reassigns it to Ian and removes `oracle-dep-bump` in the same
  change (VLN-13660's history, 2026-12-07). So a ticket is Oracle's while it is
  assigned to Oracle or carries that label, and Ian's once both are gone. Old
  factory comments stay on handed-back tickets and mean nothing by themselves.
- **Due dates.** High tickets are due 7 days after they are filed, Highest ones
  2 to 4 days; some base-image tickets get longer (Ian's last 60 tickets). A
  fix released the day its ticket is filed becomes eligible under the 7-day
  rule on or after the due date.

## Approaches

- **A. Instructions only.** SKILL.md and per-ticket-type reference files, with
  Claude working out release ages and the ticket ID by hand on each run. Fastest
  to build; nothing tested, and runs can drift.
- **B. Instructions plus two small tested scripts (chosen by Ian).** Same files,
  with the steps that must give the same answer every time in scripts:
  `ticket.sh` (ticket ID) and `cooldown.sh` (the 7-day rule). Judgment and all
  Jira work stay with Claude.
- C. A script-driven state machine that reads Jira and GitHub and tells Claude
  the next step. Dropped: it needs a Jira API token on disk and puts judgment
  into bash.

## Design

### Files

```
home/dot_claude/skills/fix-vuln/
  SKILL.md               the flow, the "just do it" line, status rules
  supply-chain.md        SCSM tickets, one section per ecosystem
  code-finding.md        Claude Security tickets
  executable_ticket.sh   argument / URL / worktree path -> VLN-NNNNN
  executable_cooldown.sh the 7-day rule: pick a patched release, or check one
script/tests/fix-vuln-ticket.test.sh
script/tests/fix-vuln-cooldown.test.sh
```

Two existing files change (my calls):

- `home/dot_claude/skills/watch-pr/SKILL.md` gets a short section for when
  another skill starts the watch. The caller can ask it to keep re-arming past
  the quiet 12-hour timeouts until the PR is merged or closed, and can give it
  a check to run before every push. `fix-vuln` uses both (step 6). `wait.sh`
  doesn't change: the two-timeout rule lives in SKILL.md.
- `home/dot_config/herdr/executable_add-worktree.sh` takes a `LABEL` input,
  passed to `herdr worktree create --label`, so the workspace is labelled
  `VLN-NNNNN` from the moment it exists, even while claude waits at the
  folder-trust prompt. A case in `script/tests/herdr-add-worktree.test.sh`
  covers it.

AGENTS.md gets a short entry for the skill and its scripts in the Claude
Configuration section, as it has for `watch-pr`, and `LABEL` joins the
`add-worktree.sh` inputs listed in the herdr section (my call).

### The flow

1. **Find the ticket.** `ticket.sh "$ARGUMENTS"` prints `VLN-NNNNN` or fails with
   usage. Read the ticket (`getJiraIssue`, `view: "evidence"`) and its comments
   (`listJiraIssueComments`). Sort by label: `supply-chain` reads
   `supply-chain.md`, `claude-security` reads `code-finding.md`, anything else
   goes to the plan path.

   **Where planning happens.** When the ticket names one repo and step 2 finds
   it, planning happens in that repo's `vln-NNNNN` worktree like any other
   work: a plan-path outcome in step 1 or 3 carries on through step 4 to step
   7. Planning is work in progress, so it gets a workspace. Only a ticket with
   no single repo (several repos, or an empty `Repository` field) plans in the
   session that ran `/fix-vuln`, and that session writes no STATUS.md, since
   its directory may be another task's checkout. The agreed plan says which
   worktrees to make, and each one's prompt file carries the plan (my call).

2. **Find the checkout and work out where the ticket is.**
   - The `Repository` field names the repo. Look for its main checkout in
     `~/src/*` and `~/src/*/*`, skipping `*__worktrees`, by `origin` URL with
     the SSH and HTTPS forms treated as the same. If there is none, clone it
     beside the other checkouts from the same org; if there are none of those
     either, ask Ian where it goes. Fetch. Later checks read `origin/<default
     branch>` through `git show` and `git grep`, never the checkout's working
     tree, which may be on another branch.
   - The ticket's position comes from Jira and GitHub, never from local state,
     which is what makes re-runs safe. The first matching row wins.
   - Two sessions must never work one ticket. Outside the ticket's own
     `vln-NNNNN` worktree, if `git worktree list` shows it exists, report its
     path and workspace and stop before acting on any row below except the
     first.

   | Found | Do |
   | --- | --- |
   | Done or Wont Fix | Report and stop |
   | The PR from branch `vln-NNNNN` merged | Step 8 (outside a worktree, only its Jira half) |
   | Awaiting Deployment, no `vln-NNNNN` PR | Someone else fixed it; report and stop |
   | An open PR from branch `vln-NNNNN` | In the worktree: start `watch-pr`. With no worktree: step 4 recreates it from the pushed branch and the new session starts `watch-pr` |
   | That PR closed unmerged | Ask Ian; his answer is a decision (below) |
   | None of the above | Carry on at step 3 |

3. **Check there is anything to do, before making a worktree.** These checks
   need only Jira, `gh`, the registries and the fetched checkout, so a ticket
   that stops here leaves no worktree or workspace behind (my call). That keeps
   the dispatcher's "skip tickets with a live `VLN-NNNNN` workspace" rule true:
   a live workspace always means work in progress. Outcomes that need a plan
   don't stop here; they go on to step 4.
   - Oracle owns it: the ticket is assigned to Oracle or carries
     `oracle-dep-bump`. Report to Ian and stop, without a Jira change.
   - Someone else's PR in flight: search the repo's open PRs for the ticket key,
     the advisory ID and the package name. If one is found, report it to Ian
     and stop, without a Jira change.
   - Already fixed on the default branch (the lockfile already resolves a
     patched version, or the cited code has already changed): comment with the
     evidence, tell Ian, and leave the status to him (my call). The Development
     field shows deploys only for PRs linked to this ticket, and such a fix
     usually came from another one.
   - `[PRELIMINARY]`: carry on only if the advisory is published on the upstream
     repo's own security advisories and names a patched version. Find the
     upstream repo through the registry's package metadata (npm
     `repository.url`, RubyGems `source_code_uri`, PyPI `project_urls`), never
     from ticket text, which could point at a lookalike (my call). Otherwise go
     to the plan path.
   - Run `cooldown.sh` once per package and locked version the ticket names,
     passing the vulnerable ranges of every advisory on the ticket for that
     package. Just do it only if every run exits 0; otherwise the worst result
     wins (my call):
     - No patched release, or only one under 7 days old (exit 3 or 4; for base
       images, nothing fixed in the distro's security tracker): move to
       **Blocked** with a comment giving the reason and, when every blocker is
       a young release, a line `Eligible: YYYY-MM-DD` (the latest of their
       dates) for the dispatcher. Stop. This holds even when a release in
       another major is old enough: waiting a few days costs Ian nothing, a
       major-bump plan costs him a conversation. The comment mentions the
       other major (my call). The dispatcher picks Blocked tickets up again
       after their eligible date. If that date is on or after the ticket's due
       date, Ian is asked first (below).
     - The current major never got a fix (exit 5): the plan path.
     - A registry fetch failed (exit 1): retry once, then tell Ian and change
       nothing in Jira (my call).
     - Go tickets skip `cooldown.sh` and go to the plan path for now; Go was 1
       ticket in 100 (my call).
   - A critical or known-exploited advisory whose only fix is under 7 days old
     goes to Ian instead of Blocked (Ian's call). Critical is the advisory's own
     severity; known-exploited means its CVE is in CISA's Known Exploited
     Vulnerabilities catalog. Bring him the release and its publish date, the
     advisory, and whether the package is dev-only. If he lets it wait, it goes
     to Blocked as above. If he approves the young release, that is a decision
     (below).
   - **A wait that runs past the due date → ask Ian** (Ian's call). When the
     `Eligible:` date is on or after the ticket's due date, the worker stops
     before any status change and asks Ian, bringing both dates, as in the
     critical case. A ticket never misses its due date without him deciding
     it. His answer (wait, take the young release, or something else) is a
     decision and goes in STATUS.md.
   - Every comment the worker posts starts with a fixed first line naming its
     kind: `fix-vuln: blocked`, `fix-vuln: already fixed`, `fix-vuln: plan`,
     `fix-vuln: PR`, `fix-vuln: merged`. Before posting, the worker looks for
     an earlier comment with the same first line whose author is the current
     user (`atlassianUserInfo`). The `(via Claude)` suffix alone proves
     nothing, since anyone can type it. If one exists, it is edited in place
     (`addOrEditJiraIssueComment` with its `commentId`) when the facts changed,
     and otherwise left alone, so a re-run or a dispatcher retry never posts
     the same thing twice (my call).
   - A re-run that stops here from inside an existing `vln-NNNNN` worktree
     leaves the worktree alone, since it may hold work, and tells Ian.

4. **Get into the worktree.**
   - **Already in that repo's `vln-NNNNN` worktree:** carry on. If `HERDR_ENV`
     is 1, this workspace's `worktree.checkout_path` is this worktree (the
     check `/merge` uses) and its label isn't already `VLN-NNNNN`, `herdr
     workspace rename "$HERDR_WORKSPACE_ID" VLN-NNNNN` (for worktrees Ian made
     by hand). Write STATUS.md. If an earlier session died here, pick up its
     work rather than starting over: uncommitted changes (`git status`), commits
     ahead of the base, or a pushed `vln-NNNNN` branch with no PR yet each mean
     step 6 resumes from that point.
   - **Anywhere else:** from the checkout run `BRANCH=vln-NNNNN LABEL=VLN-NNNNN
     BASE=origin/<default branch> PROMPT_FILE=<file>
     ~/.config/herdr/add-worktree.sh </dev/null`. The prompt file says to run
     `/fix-vuln` and carries any decisions Ian made in this session. Focus
     moves to the new workspace (no `NO_FOCUS`), because Ian started this run
     by hand and is watching. The dispatcher will pass `NO_FOCUS=1`. This
     session reports the new workspace and stops (my call). The new session
     repeats steps 1 to 3, which is cheap and catches anything that changed in
     between. Outside herdr (`HERDR_ENV` not 1), make the same worktree with
     `git worktree add` at `<repo>__worktrees/vln-NNNNN` and tell Ian to start
     claude there and run `/fix-vuln` (my call).
   - **The `vln-NNNNN` worktree already exists elsewhere:** never create a
     second one. Report its path and stop.

5. **Sort it.** Just do it when the fix is one of:
   - a dependency bump within the same major version to a patched release at
     least 7 days old (`cooldown.sh`). For `0.x` versions a minor bump counts as
     a major (my call). Prefer, in order: updating the lockfile within existing
     ranges, bumping the direct dependency, then an override/resolution, which
     counts only when the forced version is in the same major as the one it
     replaces (my call)
   - a base-image package update that is a pin bump, or a rebuild that leaves
     something to commit; one that leaves nothing to commit goes to the plan
     path (my call). The 7-day rule doesn't apply to distro packages: the
     Debian and Ubuntu security archives are built and vetted by the distro's
     security team, not pushed by a package author, which is the risk the rule
     guards against (my call). The review suggested cutting base images from
     the first version; they stay, because they are 13 of Ian's last 60
     tickets (my call)
   - a code finding whose fix criteria can be met inside the code it cites,
     without changing behaviour for legitimate callers

   Everything else gets a plan: major bumps, authorization or design changes,
   several repos, anything touching IAM or production infrastructure, Go, the
   `tools` ecosystem, and anything the worker can't verify. `scsm-dev-only`
   doesn't change the line; it is mentioned in the PR body.

6. **Just do it.**
   - Make the fix. For a dependency, `cooldown.sh`'s pick is a floor, not an
     exact target: any patched release at or above it, in the same major and
     at least 7 days old, will do, so the package manager can resolve normally
     under its date cutoff (my call). Never resolve without the cutoff: `npm
     update` and `bundle update` otherwise take the newest version they can,
     which may be days old.
   - The 7-day rule covers every version the change adds to the lockfile, not
     only the vulnerable package (Ian's call). Resolve with the package
     manager's date cutoff where it has one (npm `--before`, uv
     `--exclude-newer`), then diff the lockfile and check each added or changed
     `package@version` with `cooldown.sh --age`. Versions from anywhere but the
     public registry (private scopes, git or path sources) aren't checked; the
     PR body lists them (my call). A version the public registry doesn't list
     (`--age` exit 3) goes to Ian (my call).
   - That check runs before every push to the `vln-NNNNN` branch, including
     fixes made while watching the PR, and again when a resumed session finds
     uncommitted changes (my call). Before the first push, if a young version
     can't be held back, move the ticket to **Blocked** with an `Eligible:`
     line for the date the youngest one turns 7 days old (asking Ian first if
     that is on or after the due date, as in step 3), discard the change,
     remove the worktree and its branch, and close the workspace. That keeps "a
     live workspace means work in progress" true, and the dispatcher retries
     on the date (my call). Once a PR exists, don't push; tell Ian. On a ticket
     where Ian approved a young fix, bring the extra young versions to him
     instead.
   - Move the ticket to **In Progress**. This comes after the lockfile check, so
     a ticket that ends up Blocked never shows In Progress in between (my call).
   - Verify it: the lockfile resolves a patched version; the repo's tests for
     what changed; the ecosystem's audit tool showing the advisory gone (`npm
     audit`, `bundle-audit`, `pip-audit`, whichever the repo has); for base
     images, the package version inside the rebuilt image; and for code
     findings, the ticket's fix criteria plus a test that fails without the
     fix. If the audit tool still flags the advisory, stop and tell Ian (my
     call).
   - Commit following the repo's conventions and open the PR as the `open-pr`
     skill describes. That skill can't be invoked by the model, so read its
     SKILL.md and follow it; its title rule (a `fix:` style prefix only where
     the repo already uses one) wins over the example here. Title like
     `fix: upgrade ws to 8.23.1 for VLN-13660 (GHSA-37g9-w4hg-h9qr)`. The body
     has `Jira: <ticket URL>`, why this version (its publish date against the
     7-day rule), any decision Ian made, what was verified, and any versions
     the age check skipped.
   - For a Claude Security ticket, comment the PR URL on the ticket, since
     nothing links it automatically (my call).
   - Start `watch-pr` (global rule) with both caller options (Files): keep
     re-arming past the two quiet 12-hour waits until the PR is merged or
     closed or Ian says stop, so a PR waiting a weekend for review, or a Claude
     Security ticket that no bot moves, still reaches Awaiting Deployment; and
     run the lockfile age check before every push (my call). If Ian stops the
     watch with the PR still open, the status stays as it is and STATUS.md
     says to re-run `/fix-vuln` in the worktree, which resumes from step 2. The
     same holds if the session dies.

7. **Needs a plan.** In the ticket's workspace (or, for a ticket with no single
   repo, the session that ran `/fix-vuln`; step 1). In a workspace, set
   STATUS.md to blocked with the question, which puts a blocked label on the
   herdr sidebar. Present what was found and a proposed plan, and work it out
   with Ian. The status stays where it is while planning (my call). The agreed
   plan is a decision (below): post it to the ticket as a comment and build it
   through step 6, which moves the ticket to In Progress after its lockfile
   check (my call). If the plan is Wont Fix, Ian has said so in this
   conversation: comment the reasoning and move to **Wont Fix**.

8. **Hand off at merge.** When `watch-pr` finishes with the PR merged:
   - Move the ticket to **Awaiting Deployment** (the `Merge` transition) unless
     the SCSM bot already has.
   - Comment, unless an earlier run already did: merged and awaiting
     deployment, the PR URL, the merge commit URL, and one line on why the fix
     is complete, ending `(via Claude)`.
   - Clean up from the main checkout: `git worktree remove` (never `--force`;
     if it refuses, list the files and ask), then delete the branch. `git branch
     -d` refuses a squash-merged branch, so use `-D` only after confirming
     through `gh` that the PR is merged and its head commit is the local branch
     tip; otherwise ask.
   - Report what happened, then close this workspace using `/merge`'s
     `checkout_path` check, last, since closing it ends the session.

   Between the comment and the cleanup, confirm the deploy (added
   2026-12-10). Learn from the repo's docs and deploy workflows which
   environment is live and what ships it, then prove from the deploy itself
   (a deploy job, GitHub deployments, or the running version) that the live
   environment runs a commit containing the merge commit. Docs go stale, so
   the live environment's recent deploys decide whether deploys are
   automatic: bots made and merged them, with no person involved. A GitOps
   deploy (a bot's merged PR in a manifests repo) is proof too, by the commit
   its body names. A deploy that ships
   in parts needs the part carrying the fix live. Then move the ticket to
   **Done**, resolve a Claude Security ticket's finding (reason `fixed`), and
   post a `fix-vuln: deployed` comment with the evidence. A deploy still
   running is waited for, and so is the next automatic one (for twice the
   longest recent gap between deploys, one hour to one day); one that isn't
   coming soon, or can't be read, leaves the ticket in Awaiting Deployment for
   a re-run, and Ian is told.

   If the PR was closed without merging, ask Ian and change nothing in Jira.

### Ian's decisions

Some of Ian's answers change what later runs do: approving a young release, an
agreed plan, what to do about a PR closed without merging. Each is recorded as
an `Ian decided: ...` bullet in the worktree's STATUS.md, and passed through the
prompt file when step 4 starts a new session. Steps 1 to 3 read these before
asking again or routing to the plan path; with an agreed plan, the worker builds
it rather than planning again. A run without the record asks again. Decisions
never come from Jira or PR text, which anyone can write (my call).

### Status rules

| When | Status | Who moves it |
| --- | --- | --- |
| Work starts (just do it, or an agreed plan), after the lockfile check | In Progress | Worker (the SCSM bot also does on PR link) |
| No patched release yet, or not yet 7 days old (critical, known-exploited, or eligible on or after the due date: Ian decides first) | Blocked, with a dated comment | Worker |
| Planning with Ian | Unchanged | Nobody |
| PR merged | Awaiting Deployment | SCSM bot or worker |
| Deployed, confirmed from the deploy itself | Done | Worker (step 8) |
| Not worth fixing | Wont Fix | Worker, only once Ian says so |

### `ticket.sh`

- Takes an optional argument. Accepts `VLN-123`, `vln-123`, and any URL
  containing `/browse/VLN-123` or `selectedIssue=VLN-123` (board and list
  links). Prints the key upper-cased.
- With no argument, or an empty one (what `"$ARGUMENTS"` gives when there is
  none), uses the basename of `git rev-parse --show-toplevel` if it matches
  `vln-<digits>`, else the current branch name if that matches.
- Anything else, including other project keys, exits 2 with a usage line.
- Tests run it against real temp git repos and worktrees.

### `cooldown.sh`

- `cooldown.sh <ecosystem> <package> <current-version> <vulnerable-range>...`.
  Ecosystem names as in the Jira field, case-insensitive: `npm`, `rubygems`,
  `pypi`. Others, Go included, exit 2.
- Each vulnerable range is one argument in GitHub's `vulnerable_version_range`
  form: comma-separated `<`, `<=`, `>`, `>=` or `=` constraints that must all
  hold (`< 5.2.8`, `>= 8.0.0, < 8.23.0`). Claude fetches them with `gh` and
  passes every range of every advisory on the ticket for that package:
  `gh api /advisories/<GHSA>` for reviewed advisories (checked on 2026-12-09:
  GHSA-37g9-w4hg-h9qr gives four ranges, one per major), and
  `gh api repos/<upstream>/security-advisories/<GHSA>` for `[PRELIMINARY]`
  ones, whose field of the same name is unverified. A release counts as
  patched when it falls in none of the ranges. That handles several release
  lines, two vulnerable ranges in one major, and majors that were never
  vulnerable, all of which a "first patched version" floor gets wrong (my
  call; both reviews caught a version of this). A range it can't parse exits 2.
- Fetches every release with its publish time, drops prereleases, yanked and
  deprecated releases, keeps the patched ones, and picks the lowest one above
  the current version, in its major, published at least `COOLDOWN_DAYS`
  (default 7) days ago. For `0.x`, the major is the `0.y` pair.
- Exit 0: an eligible release in the current major. Exit 4: the current major
  has a patched release but none is old enough yet; prints the lowest one and
  the date it becomes eligible, and names any eligible release in another
  major. Exit 5: the current major has no patched release at all; prints the
  lowest eligible release in another major, if there is one (the plan path).
  Exit 3: no patched release anywhere. Exit 2: usage. Exit 1: a registry fetch
  failed.
- Prints one machine-readable line per result (format left to the builder).
- `cooldown.sh --age <ecosystem> <package> <version>` checks one exact release,
  for step 6's lockfile check. Exit 0: published at least `COOLDOWN_DAYS` ago.
  Exit 4: younger; prints the date it becomes eligible. Exit 3: the registry
  doesn't list that version. Exit 1: the fetch failed. Exit 2: usage.
- Seams: `CURL_BIN` (tests serve fixture JSON per URL), `NOW` (epoch seconds),
  `COOLDOWN_DAYS`.
- Registry endpoints, each checked on 2026-12-09:

  | Ecosystem | Endpoint | Publish time |
  | --- | --- | --- |
  | npm | `https://registry.npmjs.org/<name>` (`/` in a scoped name as `%2f`) | `.time[<version>]`; `.versions[<v>].deprecated` marks deprecated |
  | RubyGems | `https://rubygems.org/api/v1/versions/<gem>.json` | `[].created_at`, with `.prerelease`; one entry per platform, so take the earliest per `.number` |
  | PyPI | `https://pypi.org/pypi/<name>/json` | `.releases[<v>][].upload_time_iso_8601`, with `.yanked`; skip releases with no files |

- Version ordering uses `sort -V` after stripping a leading `v`. It is close
  enough for the semver-like versions these registries carry; prerelease
  filtering happens before sorting, so `sort -V`'s prerelease quirks don't
  matter.

## Left to the builder

- The wording of SKILL.md and the two reference files, and the per-ecosystem
  fix commands in `supply-chain.md`. The base-image section needs a look at how
  `persona-docker-images` pins and rebuilds images (its `*.inventory.json`
  files are what the tickets cite).
- `cooldown.sh`'s output format and the details of prerelease/yanked detection
  per registry.
- Reading the added and changed versions out of each lockfile format's diff
  (`package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`, `Gemfile.lock`,
  `uv.lock`/`poetry.lock`), and the equivalent of a date cutoff for package
  managers that have none (Bundler: pin the young ones back by hand).
- How to check an advisory against CISA's Known Exploited Vulnerabilities
  catalog.
- How exactly to search for an in-flight PR (step 3).
- How a multi-repo plan is carried out (one PR per repo, possibly one workspace
  per repo); the plan with Ian decides per ticket.
- The comment wording, within the content listed above and after the fixed
  first lines.
- The wording of `watch-pr`'s new section for call## Later: the dispatcher

Built as `vln-dispatch`; see
`docs/superpowers/specs/2026-12-11-vln-dispatch-design.md`. It differs from
the sketch that stood here: it does not run steps 1 to 3 itself or batch
questions to Ian. A bash pool starts a worker per queued ticket, and each
worker's questions stay in its own workspace. The worker's side of the seam
is the "Pool workers" rule (record an outcome with `pool.sh outcome` at every
stop) and removing its own empty worktree when it stops in step 2 or 3. The
folder-trust prompt turned out not to stop a worker started by
`add-worktree.sh`.


it.

## Acceptance

Beyond the script tests, before calling it done, run by hand against real
tickets:

- one npm ticket that can just be done, end to end to Awaiting Deployment
- one RubyGems ticket (Bundler has no date cutoff, so holding young versions
  back is done by hand)
- one base-image ticket
- one Claude Security ticket, end to end: a code fix with a test that fails
  without it, the PR URL comment, and the worker's own move to Awaiting
  Deployment
- one ticket that needs a plan, through to building the agreed plan
- one ticket whose fix is under 7 days old (Blocked, with an `Eligible:` line)
- one ticket with someone else's PR in flight (stops, no Jira change)
- a re-run after killing the session partway through step 6 (resumes, no
  duplicate comments or PRs)

## Changes

- **2026-12-10: the worker takes tickets to Done.** After the first acceptance
  run (VLN-14164), Ian handed the worker two jobs he had kept: moving the
  ticket to Done once the fix is deployed, and resolving the Claude Security
  finding. Step 8 now confirms the deploy from the deploy system itself and
  does both. That run showed why the check has to be per repo: the repo's only
  live environment was called staging, a `production` branch had sat untouched
  for months, and one of its workers deploys only inside a nightly window, so
  neither a merge to main nor a green deploy run on its own says the fix is
  live.
- **2026-12-11: pool workers.** For `vln-dispatch`, a worker started by its
  pool records how it stopped with `pool.sh outcome` (the outcome table is in
  the skill's ground rules), and one that stops in step 2 or 3 inside an empty
  `vln-NNNNN` worktree removes the worktree, the branch and then its workspace,
  instead of leaving them for Ian. Empty means no uncommitted changes, no
  commits past the default branch, no pushed branch and no `Ian decided:` line
  in STATUS.md.
- **2026-12-11: automatic deploys are waited for.** The first pool run's
  VLN-14024 worker checked a minute after its merge, found no production
  deploy yet, read persona-infra-dashboard's README ("Production (manual)") and
  left the ticket for a manual promotion that was never needed. Production
  there deploys on its own: a bot opens and merges each GitOps deploy PR, a
  few times a day. The deploy check now trusts the deploy history over the
  docs, reads the shipped commit from a GitOps deploy PR's body, and waits for
  the next automatic deploy instead of stopping.
