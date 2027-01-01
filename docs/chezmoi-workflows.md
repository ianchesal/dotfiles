# chezmoi workflows

## Mental model

The repo is a **source**, not the live config directory.

```
~/src/dotfiles/              the source (git)
  .chezmoiroot               -> "home"
  home/                      chezmoi source state
    dot_config/tmux/...      -> deployed as ~/.config/tmux/...
    dot_claude/...           -> deployed as ~/.claude/...
  nvim/                      OUTSIDE the source state - symlinked, not copied
  brew/ script/ docs/        never deployed
  justfile, just/*.just      the update fan-out only
```

Configs are **copied** into place, not symlinked. Two consequences worth
internalising:

1. **Tools write their state to the real directory, not into your git worktree.**
   `~/.claude/projects/` no longer lands in the repo. This is why `.gitignore`
   shrank from 83 rules to ~15, and why OAuth credentials are no longer sitting
   in the working tree behind a `.gitignore` line.
2. **Editing a source file is not instantly live.** It needs `chezmoi apply`.
   The one exception is `nvim/`, which is deliberately symlinked — see below.

### The nvim exception

`~/.config/nvim` is a symlink to `<repo>/nvim`, placed by a single `symlink_`
entry. Everything under it is invisible to chezmoi (`status`, `diff`, `verify`
all ignore it).

This is not convenience, it is structural. `nvim/scripts/update.lua:20` resolves
`config_dir` **script-relative** and writes `pins.json` there, while `vim.pack`
writes `nvim-pack-lock.json` against the *config* dir. Under copy mode those
two paths diverge, breaking the invariant `just nvim::commit` enforces — that
both files agree and travel in one commit. Symlinking keeps them co-located.

The side benefit: editing a plugin spec is still instantly live, on the
directory that sees ~5x more commits than any other.

---

## Daily update — `dfu`

```zsh
chezmoi git pull -- --autostash --rebase
chezmoi diff                                  # preview
read -q "Apply these changes? [y/N] "         # gate
chezmoi apply --error-on-conflict
just update && zinit update
just nvim::commit                              # dads-gaming-pc only, if pins moved
```

You get a preview and an explicit gate. Under the old symlink model `git pull`
*was* deployment — a pulled change was live in every running process before you
could look at it.

The old blind `git stash push -u` is gone. It existed only because the worktree
was chronically dirty with tool-written state, and it carried a real bug: an
`&&` chain meant any failure between stash and pop left your work silently
stashed.

**`nvim::update` is deliberately not part of `just update`, and `dfu` only runs
it on `dads-gaming-pc`** (checked via `hostname`, same pattern as
`hb_update_node`'s `tranquility` check). Running it from more than one machine
near-simultaneously produces two "Deps updates" commits that bump
`pins.json`/`nvim-pack-lock.json` to the same revs but with different
`first_seen`/`pinned_at` timestamps — a generated-file merge conflict that
can't be resolved by hand-editing (the files must never be hand-edited) except
by dropping the redundant commit. `dads-gaming-pc` is the single source of
truth for nvim plugin pins. Every other machine gets the committed pins from its
normal `dfu` pull, and `nvim::sync` (part of `just update`) then moves the
installed plugins to them: Neovim does not do that itself for a plugin already
on disk.

Two guards are retained from the original function and must not be dropped:

- refuse to run if `nvim/pins.json` or `nvim/nvim-pack-lock.json` have
  uncommitted or staged changes — this still catches an `nvim::update` run on
  `dads-gaming-pc` that was never committed before the next `dfu`
- `just nvim::commit` after `nvim::update`, on `dads-gaming-pc` only, if pins moved

`zinit update` also stays, and matters more than it looks. Neither zinit nor tpm
is managed by chezmoi: zinit bootstraps itself in `dot_zshrc`, and tpm is cloned
by `run_once_after_55-install-tpm.sh` on first apply. Both mechanisms install the
*manager* and never update the *plugins* — that is what `zinit update` here and
`prefix + U` in tmux are for.

(`.chezmoiexternal.toml` was the obvious way to do this and is the wrong one:
chezmoi re-validates externals on every `diff`, `apply` and `verify` — and this
function runs `chezmoi diff` daily — and an external whose target exists but is
not a clean git repo fails the entire apply.)

---

## Bootstrapping a new machine

```bash
sh -c "$(curl -fsLS https://get.chezmoi.io)" -- init --apply \
  --source="$HOME/src/dotfiles" ianchesal/dotfiles
```

chezmoi is a single static binary with a builtin git, so a bare machine needs
neither git nor a language runtime. It clones, runs the `run_once_` scripts
(Homebrew → Brewfile → `/etc/shells` → `chsh` → asdf+Ruby → terminfo → gh
extensions → rustup), then applies every config.

Two things to know:

- **It is not unattended.** `/etc/shells` and `chsh` need `sudo`, so it prompts
  partway through.
- **`--source` is deliberate.** chezmoi defaults to `~/.local/share/chezmoi`.
  Pinning it to `~/src/dotfiles` keeps the repo where the git worktree workflow
  expects it, and is where `~/.config/nvim` will point.

This replaces `bootstrap/cloud-workstation.sh`, which had to install Homebrew,
then asdf, then Ruby 3.3.9, before a `rake zsh` task could create a single
symlink. Rake is gone entirely now — `just` runs the update fan-out and nothing
else (see the Task Running section of CLAUDE.md).

SSH is a separate step after `chezmoi apply`, because the keys are in
1Password: enable the 1Password SSH agent, then run `just ssh::sync` (at the
console on macOS). See `docs/tools/ssh.md`. The deployed `~/.ssh/config` pins
`.pub` files with `IdentitiesOnly yes` and ssh never falls back to an on-disk
private key, so an existing personal machine needs the agent enabled (`ssh-add -l`
lists the keys; on WSL the relay running) **before** its next `dfu`.

---

## Adding a tool

```bash
chezmoi add ~/.config/newtool
chezmoi cd && git add -A && git commit -m "add newtool" && git push
```

`chezmoi add` applies `dot_` prefixes automatically at every level
(`.hidden-rc` → `dot_hidden-rc`), so source files are never hand-named.

No task-runner wiring of any kind — `just` deploys nothing. Other machines pick
it up on their next `dfu`.

If the tool also needs a package installed, add it to `brew/Brewfile` —
`home/run_once_before_20-brew-bundle.sh` installs Homebrew and everything in the
Brewfile before any config lands, so a new machine gets the tool and its config
in one `chezmoi init --apply`.

Note that adding a *new* `run_once_*` script makes it run once on **every**
existing machine at their next `chezmoi apply`, not only on new ones — chezmoi
tracks them by name and has never seen it before.

---

## Removing a tool

```bash
chezmoi forget ~/.config/oldtool     # stop managing; leave the files on disk
chezmoi destroy ~/.config/oldtool    # remove from source AND from disk
chezmoi cd && git add -A && git commit
```

Two caveats:

- **Deletion does not propagate.** Removing an entry from the source leaves the
  target orphaned on your *other* machines — it simply becomes unmanaged there.
  To actually remove it everywhere, add the path to `.chezmoiremove`. (The old symlink-era
  `rake clean` didn't propagate either, so this is not a regression, but it is
  not automatic.)
- **Tool state directories are outside chezmoi's knowledge.**
  `~/.local/share/nvim`, `~/.cache/*` and friends still need explicit cleanup.

---

## Changing a tool's settings

Two workflows. The second is new and has no equivalent under symlinks.

**(a) Edit the source, then deploy:**

```bash
chezmoi edit ~/.config/tmux/tmux.conf --apply
```

**(b) Experiment on the live file, capture when happy:**

```bash
vim ~/.config/tmux/tmux.conf                # hack on the deployed file
chezmoi diff                                 # see exactly what drifted
chezmoi re-add ~/.config/tmux/tmux.conf      # pull it back into the source
```

Under the symlink model, hacking on a live config *was* editing the git
worktree — there was no "try it, then decide." Copy mode gives a real staging
boundary.

`chezmoi status` uses two columns: the first is drift since chezmoi last wrote
the file, the second is what `apply` would change.

---

## Working on nvim

`dfu` runs `nvim::update` and `nvim::commit` automatically, but only on
`dads-gaming-pc` (see above). Elsewhere, or to run it manually:

```bash
just nvim::update      # 30-day delayed pin updates, then mason prune
just nvim::sync        # move installed plugins to the committed pins, advance nothing
just nvim::outdated    # preview eligible updates
just nvim::commit      # commit pins.json + lockfile together
```

Editing `nvim/lua/plugins/*.lua` is live immediately — no `apply`. See
[the nvim exception](#the-nvim-exception) for why.

---

## Command reference

| Task | Command |
| --- | --- |
| What would change? | `chezmoi diff` |
| What has drifted? | `chezmoi status` |
| Deploy | `chezmoi apply --error-on-conflict` |
| Deploy one path | `chezmoi apply --error-on-conflict ~/.config/tmux` |
| Pull + deploy | `chezmoi update` (no gate — prefer the `dfu` flow) |
| Go to the source repo | `chezmoi cd` |
| Where is the source? | `chezmoi source-path` |
| What does chezmoi own? | `chezmoi managed` |
| Start managing a file | `chezmoi add <path>` |
| Capture a live edit | `chezmoi re-add <path>` |
| Edit source + deploy | `chezmoi edit <path> --apply` |
| Stop managing | `chezmoi forget <path>` |
| Remove everywhere | `chezmoi destroy <path>` |
| Resolve drift interactively | `chezmoi merge-all` |

---

## Gotchas

- **`.chezmoi.workingTree` is the repo root; `.chezmoi.sourceDir` is
  `<repo>/home`.** Under `.chezmoiroot`, templates that need the repo (the nvim
  symlink, the Brewfile path) must use `workingTree`.
- **`sourceDir` comes from `home/.chezmoi.toml.tmpl`.** `chezmoi init`
  renders it into `~/.config/chezmoi/chezmoi.toml`. If that file goes missing,
  chezmoi silently uses `~/.local/share/chezmoi`; `dfu` refuses with "not a git
  checkout", and `chezmoi init --source ~/src/dotfiles` regenerates it. After
  the template changes, chezmoi warns `config file template has changed` until
  `chezmoi init` is rerun.
- **Drift protection is machine-local.** `chezmoistate.boltdb` lives beside the
  config, not in the repo. On a machine chezmoi has not written to before,
  every existing file counts as pre-existing and unmanaged, and `apply` will
  **not** prompt. `chezmoi diff` first is the only safeguard.
- **chezmoi never backs up what it replaces.** There is no `.bak`, no restore
  command. `purge` removes chezmoi's own state and leaves your dotfiles in
  place; `destroy` deletes both sides.
- **`create_` means seed once, never touch again.** That is what protects an
  existing `~/.claude/settings.json` — including work-specific keys on a work
  machine — from being overwritten by the skeleton.
- **`~/.work_machine` stays a runtime check.** `git/gh-dash/gh-dash.sh` reads
  the file itself rather than being templated at apply time, so tmux popups and
  cron agree with interactive shells. Both `config.yml` and `config-work.yml`
  deploy everywhere.
- **Every config deploys on every platform.** No OS gating: a kitty config on a
  Linux box is inert, and not worth a template guard to suppress. The exception
  is `~/.ssh` and `~/.1password` (see `home/.chezmoiignore`).
- **`~/.claude.json` is a sibling of `~/.claude`**, outside chezmoi's target
  set. Its 0600 chmod is handled by `run_once_after_70-chmod-claude-json.sh`.
- **`run_once_` scripts always run against the real `$HOME`.** `--destination`
  redirects file deployment but does **not** change `$HOME`, so testing an apply
  against a scratch directory will still execute setup scripts against your
  actual home directory. Always pass `--exclude=scripts` when applying to a
  scratch destination.
- `~/.ssh` is not deployed on a box that has `~/.work_machine` or
  `/etc/workstation-startup.d`. Touch the flag **before** the first apply on a
  work machine — chezmoi keeps no backup of the `~/.ssh/config` it would replace.
