# dotfiles/pi

Configuration for [pi](https://pi.dev) (`@earendil-works/pi-coding-agent`), a
command-line coding agent, running on OpenRouter so models can be swapped.
**Personal machines only**: `home/.chezmoiignore` keeps `~/.pi` off work
machines and the cloud workstation, and the `pi::` recipes refuse or no-op there.
pi itself is installed by its own installer (`just pi::install`), never by a
`run_once_` script.

## Setting up a machine

1. `just pi::install` -- runs pi.dev's installer, points pi at Homebrew's node,
   and checks out the vendored skills
2. Put the OpenRouter key in `~/.secrets` (mode 600) as
   `export OPENROUTER_API_KEY=...`, copied from the 1Password item. Never
   `/login openrouter` inside pi: a stored credential in `auth.json` wins over
   the variable
3. `chezmoi apply ~/.pi`
4. Inside herdr, `herdr integration install pi` so herdr can tell when pi is
   working, which the `subagent` tool waits on
5. `just doctor` -- the pi section checks all of the above

The first time pi starts in a repo with project skills (this one has
`.agents/skills/`), it asks whether to trust the project.

## Layout

```
pi/settings.json                      Keys the repo owns in ~/.pi/agent/settings.json:
                                      default model, the Ctrl+P model cycle, retry policy, packages, skills, extensions
pi/vendor                             Vendored skill slices (impeccable), pinned to tags
home/dot_pi/agent/
  modify_settings.json.tmpl           Merges pi/settings.json into the live file on every apply
  AGENTS.md.tmpl                      Global instructions; same template as ~/.claude/CLAUDE.md
  herdr-context.md.tmpl               herdr policy; same template as Claude's
  extensions/herdr-subagent/          `subagent` tool: sub-agents as pi agents in herdr panes
  extensions/herdr-context/           Adds the herdr policy to pi's system prompt inside herdr
  extensions/herdr-status/            STATUS.md -> herdr sidebar, through Claude's herdr-status.sh
```

pi rewrites `settings.json` itself, so it is not tracked whole. A change made in
pi's `/settings` to a key the repo owns is reverted by the next apply; change it
in `pi/settings.json`.

## Skills

- Third-party: superpowers and mattpocock/skills as git packages pinned to
  release tags, impeccable as a sparse vendored checkout. `just pi::outdated`
  shows releases at least 7 days old; the repo's `bumping-pi-pins` skill moves
  the pins
- Ian's own dev skills (`coordinator`, `dependabot`, `merge`, `open-pr`,
  `rebase`, `spec-review`, `watch-pr`, `worktree`) are loaded from
  `~/.claude/skills`, so there is one copy, shared with Claude Code
- `just pi::skills` lists what pi loads and where each comes from

## In herdr

- Sub-agents (superpowers' subagent workflows, `spec-review`, PR watchers) run
  as pi agents in herdr panes beside the caller, so you can watch and answer them. A
  foreground one closes its pane after returning its report. A successful background one
  writes a report, shows you its path, and closes its pane. If the notification cannot be shown,
  it labels the pane `report ready` instead. Blocked or incomplete ones keep theirs. Background cleanup
  lasts only while the launching pi session remains alive, and a pause for input ends that watcher's automatic cleanup
- Opening a PR from pi starts a `watch-pr-<number>` pi in a side pane
- `add-worktree.sh` and `open-worktree.sh` start pi by default on personal
  machines and claude on work machines; `add-worktree.sh` also takes
  `AGENT_KIND=pi`, and `coordinator` and `worktree` start pi workers when run
  from pi
- Writing STATUS.md titles the pane and labels a block, as for Claude

## Tasks

- `just pi::install` -- install pi with pi.dev's installer (personal machines only)
- `just pi::update` -- update pi and its packages; part of `just update`
- `just pi::vendor` -- check out the vendored skill slices at their pinned tags
- `just pi::outdated` -- show pins with a release at least 7 days old
- `just pi::skills` -- list the skills pi loads
- `just pi::link-node` -- pin pi to Homebrew's node
- `just pi::purge-legacy` -- remove pi installs that predate the installer
