# Dotfiles

This file provides guidance to AI agents working on this repository.

## Target Platforms

- macOS (zsh/Kitty), Debian Linux, and WSL2
- Changes should be portable across all three unless explicitly platform-specific

## Deployment (chezmoi)

- Deployment is **chezmoi**, not Rake. The repo is a *source*; configs are
  copied into place, not symlinked
- `.chezmoiroot` contains `home`, so the chezmoi source state lives in `home/`
  and **everything else at the repo root is invisible to chezmoi**: `asdf/`,
  `bootstrap/`, `brew/`, `claude/`, `debian/`, `docs/`, `just/`, `nvim/`, `pi/`,
  `script/`, `slack/`, `terminal/`, `winterm/`, plus `justfile`, `README.md`,
  `TODO.md`, and the `.agents/`, `.claude/`, `.devcontainer/` and `.github/` dirs
- Four chezmoi control files: `.chezmoiroot` at the repo root;
  `home/.chezmoiremove`, which lists paths chezmoi should delete from a machine
  on the next apply; `home/.chezmoiignore`, a template that skips `~/.ssh`, `~/.aws` and `~/.pi` on
  work machines (`~/.work_machine`) and the cloud workstation
  (`/etc/workstation-startup.d`), and skips `~/.1password` everywhere but macOS;
  and `home/.chezmoi.toml.tmpl`, which `chezmoi init` renders
  into `~/.config/chezmoi/chezmoi.toml` with `sourceDir` set to the repo root.
  The bootstrap one-liner's `--source` lasts one invocation, so without that
  template a fresh machine falls back to `~/.local/share/chezmoi` and every
  `.chezmoi.workingTree` lookup (including `dfu`'s) points at nothing. Editing
  the template makes chezmoi warn `config file template has changed` on every
  machine until `chezmoi init` is run there
- Source naming: `home/dot_config/tmux/` → `~/.config/tmux/`, `dot_` at **every**
  level. `chezmoi add` applies the prefixes for you — don't hand-name files
- Prefixes in use: `executable_` (exec bit, 21 entries), `create_` (seed once,
  never clobber — one entry, `home/dot_claude/create_private_settings.json`, and
  what protects `~/.claude/settings.json`), `symlink_` (the entry's contents are
  the link target — three entries, `symlink_nvim.tmpl`,
  `symlink_agent.sock.tmpl` (macOS 1Password agent socket) and
  `dot_config/zsh/symlink_dot_zshenv.tmpl` (see Zsh Configuration)), `private_` (0700
  dirs / 0600 files: `private_dot_ssh`, `private_dot_ssh/private_config`,
  `private_dot_1password`, `private_dot_aws/modify_private_config.tmpl`, plus
  `create_private_settings.json`) — it applies
  per entry, so a file inside a `private_` dir still needs its own prefix,
  `modify_` (two entries, `dot_pi/agent/modify_settings.json.tmpl` and
  `private_dot_aws/modify_private_config.tmpl`: a script fed
  the live file on stdin whose stdout becomes the new file, for a file the app
  rewrites itself -- see Pi Configuration),
  `run_once_before_*` (one entry, the Brewfile bootstrap) and `run_once_after_*`
  (four entries, setup scripts). Ordering matters: `before` runs ahead of any
  config being written, `after` once everything has landed
- `home/.chezmoitemplates/` holds templates shared between targets, pulled in
  with `{{ template "<name>" <data> }}`. One so far: `agent-instructions.md`,
  rendered into both `~/.claude/CLAUDE.md` and `~/.pi/agent/AGENTS.md`
- **In templates the repo root is `.chezmoi.workingTree`**, never
  `.chezmoi.sourceDir` (which resolves to `<repo>/home`)
- **`nvim/` is deliberately NOT in the source state.** It stays at the repo root
  and `~/.config/nvim` is a `symlink_` entry pointing at it, so editing a plugin
  spec is instantly live and `update.lua` keeps writing `pins.json` beside the
  lockfile. Everything under `~/.config/nvim` is invisible to `chezmoi
  status`/`diff`/`verify` — that is intended
- Every config deploys on every platform. No OS gating: a kitty config on Linux
  is inert and not worth a template guard. The exceptions are `~/.ssh` (and
  the macOS-only `~/.1password` symlink), `~/.aws` and `~/.pi`, gated in
  `home/.chezmoiignore` — see SSH, AWS and Pi Configuration
- `~/.work_machine` stays a **runtime** check
  (`home/dot_config/gh-dash/executable_gh-dash.sh` reads the file itself) so
  tmux popups and cron agree with interactive shells. Both `config.yml` and
  `config-work.yml` deploy everywhere
- chezmoi does **not** back up what it replaces, and its drift protection is
  machine-local (`chezmoistate.boltdb` is not in the repo). On a machine chezmoi
  has never written to, `apply` replaces pre-existing files with no prompt —
  `chezmoi diff` first is the only safeguard
- **From a worktree, always pass `--source`.** The invocation is
  `chezmoi --source "$(git rev-parse --show-toplevel)" ...`, which is correct
  from any directory inside the worktree — `"$PWD"` only works at its root, and
  from `script/` or `home/dot_config/` points chezmoi at something that is not a
  source state at all.
  `~/.config/chezmoi/chezmoi.toml` pins `sourceDir` to the main checkout, so a
  bare `chezmoi diff`/`apply` run inside `dotfiles__worktrees/<branch>` reads
  **main's** source state, not the edits in front of you. The diff reads
  backwards — chezmoi proposing to revert your change is indistinguishable at a
  glance from your change being applied — and `apply` really does revert it.
  Point `--source` at the worktree **root**, not `<worktree>/home`:
  `.chezmoiroot` is honoured from there and resolves the source state to
  `<worktree>/home` itself. Scope the path as well
  (`chezmoi --source "$(git rev-parse --show-toplevel)" apply ~/.config/tmux`):
  unscoped, it also repoints the `~/.config/nvim` symlink at the worktree, and
  that outlives the worktree

## Task Running (just)

- `just` owns the "update everything" fan-out and the tool utilities that have
  no chezmoi equivalent. It **deploys nothing** — that is chezmoi's job
- Replaced a Rakefile in September 2026. The point was to stop needing a Ruby
  runtime, bundler and gems to shell out; Ruby stays on these machines for work
  and for Mason's `ruby-lsp`/`rubocop`, but nothing in this repo bootstraps it
- Root `justfile` holds the fan-out (`update`), `lint`, `test`, and
  `install-runtimes`. Per-tool recipes live in `just/<tool>.just` and are
  addressed with `::` — `just brew::update`, `just asdf::prune-preview`
- `export REPO := justfile_directory()` in the root justfile is how modules find
  the repo: **a module recipe runs with `just/` as its working directory**, not
  the repo root and not the tool's directory, so always reach other paths
  through `$REPO` — never a relative path. `winterm::install` copying
  `$REPO/winterm/settings.json` is the one recipe that touches a tool directory
- Each `just/<tool>.just` must repeat `set shell := ["bash", "-eu", "-o", "pipefail", "-c"]`
  — modules do **not** inherit settings from the root justfile
- A module cannot depend on a sibling module's recipe. Either compose them in the
  root justfile (`install-runtimes`) or shell back through
  `just --justfile "$REPO/justfile" <mod>::<recipe>` (`asdf::install`)
- Anything with real logic is a script in `script/`, not a recipe: `asdf-prune`,
  `gem-cleanup`, `nvim-commit`, `gen-claude-completions.py`. Scripts take env
  var seams (`ASDF_BIN`, `GEM_BIN`, `TOOL_VERSIONS`) so `script/tests/*.test.sh`
  can drive them against fakes
- `script/asdf-prune` and `script/gem-cleanup` need bash 4+ (`mapfile`); macOS
  ships bash 3.2, so `brew/Brewfile` installs bash and both scripts fail loudly
  if they end up on an older one

## Bootstrapping a new machine

- One command: `sh -c "$(curl -fsLS https://get.chezmoi.io)" -- init --apply
  --source="$HOME/src/dotfiles" ianchesal/dotfiles`. Only `curl` and `git` need
  to pre-exist (Homebrew's installer needs them)
- `home/run_once_before_20-brew-bundle.sh` is what makes that true: it installs
  Homebrew and everything in `brew/Brewfile` **before** any config is written,
  so the tools exist before their configs land. Without it a fresh machine gets
  a zsh config with no zsh and a `dfu` that calls a `just` that was never
  installed
- It reads `CHEZMOI_WORKING_TREE` (the repo root), **not** `CHEZMOI_SOURCE_DIR`
  — `.chezmoiroot` makes the latter `<repo>/home`, and `brew/` sits outside the
  source state
- Adding any new `run_once_*` script makes it run once on **every** existing
  machine at its next `chezmoi apply`, not just on new ones
- Homebrew 7 refuses to load a formula/cask from a non-official tap until it is
  trusted, and the trust store is **machine-local**
  (`$XDG_CONFIG_HOME/homebrew/trust.json`, else `~/.homebrew/trust.json`) so
  chezmoi cannot carry it. `brew/trusted` is the repo's declared list and
  `script/brew-trust` applies it; both bootstrap paths run it *before* `brew
  bundle`, and the script is called directly rather than via `just` because
  `just` is one of the things `brew bundle` installs. Adding a third-party tap
  to `brew/Brewfile` **requires** a matching `brew/trusted` entry or the next
  fresh machine fails to bootstrap — prefer a `formula`/`cask` entry over a
  `tap` entry, which grants trust to everything in that repo forever
- Two steps stay out of `chezmoi apply` on purpose: `just shell::set-default`
  (`/etc/shells` + `chsh` needs sudo and can lock you out of a box) and `just
  install-runtimes` (slow, and compiles Ruby)
- `just doctor` is a read-only health check — core tooling, bash 4+, chezmoi
  source, Brewfile coverage, third-party tap trust, gh extensions, asdf runtimes vs
  `~/.tool-versions`, login shell.
  Run it after a bootstrap or when something feels off
- `bootstrap/cloud-workstation.sh` is now a thin wrapper over exactly that path,
  plus the kitty terminfo a remote box needs (`just kitty::terminfo`)

## Build/Test/Lint Commands

- Deploy dotfiles: `chezmoi apply --error-on-conflict` (preview first with `chezmoi diff`)
- Deploy one path: `chezmoi apply --error-on-conflict ~/.config/tmux`
- Daily update: `dfu` (pull → diff → confirm → apply → `just update` → `zinit update`)
- Start managing a new file: `chezmoi add <path>`; capture a live edit: `chezmoi re-add <path>`
- Stop managing: `chezmoi forget <path>`; remove entirely: `chezmoi destroy <path>`
- List all tasks: `just --list --list-submodules` (just owns **only** the update fan-out and a few tool utilities — it deploys nothing, and there is no `all` or `clean`)
- See `docs/chezmoi-workflows.md` for the full day-to-day workflows
- Verify chezmoi still behaves as this layout assumes (run after a chezmoi
  upgrade): `script/verify-chezmoi-assumptions.sh` — scratch-dir only, never
  touches the real home
- Health-check a machine: `just doctor`
- Lint shell scripts and justfiles: `just lint` — shellcheck (`--severity=warning`),
  an `ast.parse` syntax check on `script/gen-claude-completions.py`, and
  `just --fmt --check`. This is exactly what CI runs (`.github/workflows/ci.yml`).
  Markdown is **not** linted: there is no markdown linter in the Brewfile, in
  `just lint`, or in CI
- Run the shell script tests: `just test-scripts`; those plus the nvim specs: `just test`
- Update configurations: `just update`
- Update Neovim plugins (30-day delayed): `just nvim::update`
- Move installed Neovim plugins to the committed pins, advancing nothing: `just nvim::sync` (also runs in the `update` fan-out, so `dfu` covers it)
- Preview eligible Neovim plugin updates without applying: `just nvim::outdated`
- Check and commit Neovim dependency updates: `just nvim::commit`
- Remove Mason packages no longer wanted by the config: `just nvim::mason-prune` (runs automatically as the last step of `nvim::update`)
- Preview which Mason packages would be pruned: `just nvim::mason-outdated`
- Run Neovim machinery tests: `nvim --headless -u NONE -l nvim/tests/<name>_spec.lua` (delay, gitops, loader, sync)
- Preview the prompt across paths, git states and exit codes: `just ohmyposh::preview`
- Reload tmux config in all sessions: `just tmux::reload`
- Update zsh plugins: `zinit self-update && zinit update` (also run by `dfu`)
- Install the Rust toolchain: `just rust::install`
- Update rustup and Rust toolchains: `just rust::update`
- Install everything in `brew/Brewfile`, upgrading anything out of date: `just brew::install` (the run-once bootstrap doesn't re-run when the Brewfile changes, so this is how an existing machine picks up a new package)
- Update Homebrew packages: `just brew::update`
- Trust the third-party taps declared in `brew/trusted`: `just brew::trust`
- Install any missing gh CLI extensions: `just git::install-extensions` (also run by `git::update`, so `dfu` covers it; the run-once script skips them when logged out and never retries)
- Install any missing Claude Code plugins listed in `claude/plugins`: `just claude::install-plugins` (also run by `claude::update`, so `dfu` covers it; work machines included)
- Update yt-dlp: `just ytdlp::update`
- Install the gcloud CLI from Google's official archive into `~/google-cloud-sdk` (where the OMZ gcloud plugin finds it; never the brew cask): `just gcloud::install`
- Remove it, keeping `~/.config/gcloud` logins: `just gcloud::uninstall` (`FORCE=1` skips the prompt)
- Update gcloud components: `just gcloud::update`
- Uninstall asdf tool versions older than the one in use: `just asdf::prune` (`FORCE=1` skips the confirmation prompt)
- Preview which asdf tool versions would be pruned: `just asdf::prune-preview`
- Install the fonts listed in `just/fonts.just` (Homebrew casks; on macOS also strips the download quarantine so Font Book sees them): `just fonts::install`
- Install the `xterm-kitty` terminfo on a remote Linux box so kitty clients get a working TERM (no-op if present; `FORCE=1` reinstalls): `just kitty::terminfo`
- Move a live `~/.claude/settings.json` off the workmux hooks and onto the herdr pair, showing the diff and asking first: `just claude::herdr-hooks` (`FORCE=1` skips the prompt)
- Install or refresh herdr's agent skill for Claude Code (`~/.claude/skills/herdr`, regenerated from `herdr --skill`): `just herdr::skill` (also runs in the `update` fan-out)
- Install pi with pi.dev's installer (on demand, never automatic, personal machines only): `just pi::install`
- Check out pi's vendored skill slices (`pi/vendor`) under `~/.pi/agent/vendor`: `just pi::vendor` (also run by `pi::install` and `pi::update`)
- List the skills pi loads and where each comes from: `just pi::skills`
- Show which third-party pi pins have a release at least 7 days old: `just pi::outdated` (moving them is the repo `bumping-pi-pins` skill, driving `script/pi-pins bump`)
- Update pi and its extensions: `just pi::update` (also runs in the `update` fan-out, so `dfu` covers it)
- Pin pi to Homebrew's node: `just pi::link-node` (also run by `pi::install` and `pi::update`)
- Pull `~/.ssh/config.d` host blocks from 1Password: `just ssh::sync` (also runs in the `update` fan-out)
- Remove pi installs that predate pi's own installer: `just pi::purge-legacy` (preview with `just pi::purge-legacy-preview`; `FORCE=1` skips both the prompt and the running-session refusal)

## Code Style Guidelines

- Shell: bash with `set -euo pipefail`; must pass `shellcheck --severity=warning`
- justfiles: must pass `just --fmt --check`
- Line length limit: 160 characters
- Indentation: 2 spaces
- Prefer single quotes for strings unless interpolation is needed
- Use snake_case for methods and variables
- Shell scripts should use proper error handling
- Document every `just` recipe with a `#` comment on the line directly above it — that comment is what `just --list` shows
- Method naming: Use descriptive names that reflect functionality
- File organization: Group related files by tool/function in separate directories

## AeroSpace Configuration

- A tiling window manager that uses the tree paradigm made popular by the [i3 window manager](https://i3wm.org/)
- Located in `.config/aerospace` following XDG directory structure
- Uses a TOML format for configuration
- The guide for how to configure AeroSpace can be found [here](https://nikitabobko.github.io/AeroSpace/guide)
- The Github project for AeroSpace can be found [here](https://github.com/nikitabobko/AeroSpace)

## Tmux Configuration

- Source state is `home/dot_config/tmux/`, deployed to `~/.config/tmux`. It is
  **copied like everything else, not symlinked** — `nvim/` is the only `symlink_`
  entry that points into the repo, so a tmux edit needs a `chezmoi apply` to go live
- Main configuration in `tmux.conf`, theme in `theme.conf`. Also present:
  `theme-gcw.conf` (cloud-workstation variant), `tmux-lite.conf`, and
  `executable_open-repo.sh` (`prefix+w` → "open repo")
- `tmux-lite.conf` is the standalone twin of the bash fallback: one file, no
  TPM, no plugins, no helper scripts, tmux 3.0+. It inlines the plugin
  behaviour that shapes the feel (vim-tmux-navigator's `C-h/j/k/l`, tmux-yank
  via OSC 52, prefix-highlight, tmux-sensible defaults) and copies the key
  bindings and palette of `tmux.conf` + `theme.conf` -- **keep it in step when
  those change**. `bootstrap/tmux-lite.sh` installs it as `~/.tmux.conf` on a
  box chezmoi doesn't manage. It also deploys to `~/.config/tmux/` everywhere,
  where it is inert
- Uses TPM (Tmux Plugin Manager) for plugins, installed to `~/.config/tmux/plugins/`
- VHS Era theme with powerline-style status bar segments and double-arrow separators
- Custom helper scripts live alongside the config in `home/dot_config/tmux/` and
  carry the `executable_` prefix — `executable_git-aware-popup.sh` deploys as
  `~/.config/tmux/git-aware-popup.sh`
- Plugin-specific configuration is grouped in labeled sections within `tmux.conf` (not inline with plugin declarations)
- Status bar uses the VHS Era color palette defined in the Oh My Posh section
- TPM bootstrap (`run '~/.config/tmux/plugins/tpm/tpm'`) must always be the last line in `tmux.conf`

## Herdr Configuration

- herdr (https://herdr.dev) is an agent-aware multiplexer, trialled as a tmux
  replacement from October 2026 and the daily driver since November 2026. The
  tmux config is still deployed, but no Claude skill or hook depends on it any
  more; nothing starts herdr automatically. workmux was removed in December
  2026: `home/.chezmoiremove` deletes its configs, but the formula and its tap
  have to be uninstalled by hand on each machine
- Installed from homebrew-core (`brew/Brewfile`), so `just brew::update` owns
  upgrades and `update.version_check = false` keeps herdr's own updater quiet
- Source state is `home/dot_config/herdr/`: `config.toml`,
  `executable_nav.sh`, `executable_open-repo.sh`,
  `executable_add-worktree.sh`, `executable_open-worktree.sh`,
  `executable_remove-worktree.sh` and `executable_machines.sh`. Validate an edit with
  `HERDR_CONFIG_PATH=home/dot_config/herdr/config.toml herdr config check`;
  after `chezmoi apply`, `herdr server reload-config` picks it up
- **herdr's settings screen writes back to `config.toml`**, so a change made
  there is overwritten by the next apply. Edit the repo copy. `session.json`,
  `sessions/` and `.plugins.lock` in the same dir are runtime state chezmoi
  ignores
- Shaped to feel like `tmux.conf`: tmux session → herdr workspace, window → tab,
  pane → pane. `prefix+s` is the Go To picker (settings moved to `prefix+,`),
  `prefix+d` detaches, `prefix+g`/`prefix+h` are the lazygit/gh-dash popups,
  `Shift-Left/Right` switch tabs, `prefix+|`/`_`/`\` split, `prefix+c` opens a
  tab without the name prompt. `prefix+h` is taken, so `focus_pane_left` moved
  to `ctrl+alt+h`. `prefix+f` (`open-repo.sh`) is "open repo":
  fzf a checkout under `~/src`, focus its workspace or create one at the root.
  herdr records a workspace's `worktree.checkout_path` only once it has
  worktrees of its own, so a plain workspace is matched by label, as tmux
  matched session names. `prefix+a` (`add-worktree.sh`) is "add": `herdr
  worktree create` into `<repo>__worktrees/<branch>` (not herdr's default
  `~/.herdr/worktrees`), then starts claude on work machines or pi elsewhere
  in its root pane. herdr refuses to create worktrees from a linked worktree,
  so the script resolves the main checkout through `git --git-common-dir`. claude parked at
  its trust prompt returns `agent_not_ready`, which counts as success. A
  claude slower than `agent start`'s 30s readiness wait returns `timeout`, and
  herdr then **drops the name** while claude keeps starting (0.9.5), so both
  scripts wait for herdr to detect it and `agent rename` it themselves. When
  the pane's shell has a `claude-oracle` command (on work machines, a function
  in the unmanaged `~/.zsh_local`), that runs instead. The script asks
  `$SHELL -ic 'command -v claude-oracle'`, because a bash popup can't see a
  zsh function. `agent start --kind` only runs the kind's own executable, so
  the script `pane run`s `claude-oracle` instead, polls `agent get <pane>`
  until herdr detects claude, then `agent rename`s it to the branch's agent
  name. herdr's own `prefix+shift+g` still works but opens a bare shell in
  `~/.herdr/worktrees`
- `prefix+o` (`open-worktree.sh`) is "open": fzf the repo's linked
  worktrees (open ones marked), then `herdr worktree open`, which focuses the
  workspace if one exists and otherwise creates it, adopting a plain
  `prefix+f` workspace as the group parent rather than duplicating it. Only a
  newly created workspace gets an agent, selected the same way as in
  `prefix+a` (`claude-oracle` when appropriate and the shell has it). herdr's
  default `prefix+o` (`open_notification_target`) is unbound by name in
  `config.toml`: if a
  config names both, herdr keeps the built-in and drops the command
- `prefix+shift+a` (`remove-worktree.sh`) is "remove": the focused
  worktree, its branch and its workspace, with a y/N before the removal, before
  forcing past dirty files, and before `-D` on an unmerged branch. It must not
  use `herdr worktree remove`: that closes the workspace the popup runs in,
  which kills the popup before the branch step. git removes the checkout and
  branch, and `herdr workspace close` runs last. herdr's built-in
  `remove_worktree` (keeps the branch) is on `prefix+shift+k`
- `prefix+m` (`machines.sh`) enables/disables saved SSH machines by label.
  `herdr machine enable|disable` accepts only the 32-hex profile id (labels
  are rejected) and herdr's zsh completion offers filenames there, so the
  script feeds fzf `machine list --json` with the id as a hidden first column.
  Enter runs `machines.sh toggle {+1}` and reloads, so the popup stays open
  showing the new state; Tab marks several, Esc closes
- Popup commands run in the focused pane's directory with `HERDR_SOCKET_PATH`
  and `HERDR_ACTIVE_{PANE,TAB,WORKSPACE}_ID` set; tests drive the scripts
  through a `HERDR_BIN` fake (`script/tests/herdr-*.test.sh`)
- **Keys are handled by the server, with the server's config.** A local
  herdr attached to a remote session (`herdr machine enable`, `herdr
  --remote`) runs that box's bindings, not the Mac's. On a box chezmoi doesn't
  manage there is no config, so Ctrl-h/j/k/l and every `[[keys.command]]`
  silently fall through to the shell. `bootstrap/herdr-lite.sh` (rerun by the
  bash parachute's `dfu`) fetches the real `config.toml` and helper scripts
  there; nav.sh needs only `jq`. `herdr machine add` installs herdr to
  `~/.local/bin`, often off the server's PATH, so nav.sh falls back to it
- Popups inherit the **server's** environment, frozen when it started.
  `herdr --remote` (and a saved SSH machine) starts the remote server from a
  non-interactive SSH shell, which reads `.zshenv` → `.zprofile` but never
  `.zshrc` -- so a tool a popup needs must be on PATH from `.zprofile`, which is
  why linuxbrew is listed there and not left to `brew shellenv`. Without it,
  lazygit/gh/fzf exit 127 (open-repo exits 0 silently). An environment fix
  reaches a running server only via `herdr server stop` and a fresh start
- Key names: `prefix+|`, `prefix+_`, `prefix+[`, `prefix+{` and `prefix+}` must
  be literal -- herdr rejects `pipe`, `underscore` and `bracketleft`/`leftbracket`,
  while `minus`, `comma` and `backslash` are named
- `prefix+[` is copy mode, as in tmux. `copy_mode` is a real action that
  `herdr --default-config` does not list, and binding anything else to its key
  silently disables it -- `herdr config check` only reports the clash when the
  config names both, so `config.toml` pins `copy_mode` explicitly. Before
  binding a new key, put it in a scratch config beside the action it might
  shadow and run `config check`
- `prefix+}`/`prefix+{` are `next_agent`/`previous_agent`, walking the sidebar's
  agents list (herdr has no key that focuses the panel itself)
- `Ctrl-h/j/k/l` is vim-tmux-navigator rebuilt for herdr, with no herdr plugin
  (plugin state is machine-local and chezmoi cannot carry it). `nav.sh` is a
  detached `[[keys.command]]`: if the focused pane's foreground process is
  vim/nvim/fzf it `send-keys` the chord through, otherwise `pane focus`es.
  Focus wraps at the layout's edges as tmux's did; herdr has no wrap option,
  so on an edge (`changed: false`) `nav.sh` walks the opposite way until focus
  stops moving, and never while zoomed.
  `nvim/lua/plugins/vim-tmux-navigator.lua` does the editor half: `wincmd`,
  and at an edge `nav.sh --no-passthrough` (so the key isn't bounced back into
  nvim) when `$HERDR_PANE_ID` is set, `TmuxNavigate*` otherwise. Both use `--current`/the active pane rather than a
  saved pane id, because herdr renumbers pane ids when a pane closes, and both
  fall back from `$HERDR_BIN_PATH` to `herdr` on PATH because that variable is
  a Cellar path a brew upgrade deletes under a running server
- That spec sets `tmux_navigator_no_mappings`: vim-tmux-navigator's `plugin/`
  script is sourced after `config()` and otherwise replaces the custom maps
- `herdr integration install claude` (agent-state hooks) edits
  `~/.claude/settings.json`, which is machine-local -- run it by hand per
  machine, never from a recipe. In v11 it only reports claude's session id and
  transcript path on SessionStart; herdr reads working/blocked/done off the
  screen either way. `just doctor` warns when it is missing or outdated
- **claude is herdr-aware** through three pieces, all no-ops outside herdr:
  - `home/dot_claude/hooks/executable_herdr-context.sh`, a SessionStart hook
    (`startup|resume|clear|compact`) that prints the workspace/tab/pane IDs and
    then `herdr-context.md` beside it (rendered from
    `home/.chezmoitemplates/herdr-context.md`, which pi shares). SessionStart stdout becomes session
    context, so the policy -- long jobs in side panes, sibling agents in herdr
    panes instead of Agent-tool subagents, focus and closing rules -- costs
    nothing in sessions outside herdr. **Edit the policy in
    `home/.chezmoitemplates/herdr-context.md`**: Claude-only sections (the
    STATUS.md sidebar hook, delegating to sibling claudes by hand) sit behind
    `{{ if eq .agent "claude" -}}`, and pi gets its own sub-agent section
  - `home/dot_claude/hooks/executable_herdr-status.sh`, a PostToolUse hook on
    `Write|Edit|MultiEdit`: when claude writes a `STATUS.md` it sets the pane
    title to the task name, labels `State: blocked` on the done/idle states
    (`pane report-metadata --source claude-status`), and fires a herdr
    notification when the block is a `~/src/handoff` script. It can't see shell
    redirects, so the policy tells claude to use Write/Edit for STATUS.md.
    pi's `herdr-status` extension runs the same script with
    `HERDR_STATUS_AGENT=pi` (`--source pi-status`)
  - herdr's own skill (`herdr --skill`) installed to `~/.claude/skills/herdr`
    by `just herdr::skill` (in the `update` fan-out). Generated per herdr
    version and untracked, like the `_claude` completion spec
  Both hooks sit in the `create_private_settings.json` seed as
  `bash ~/.claude/hooks/<name>.sh`. An existing machine gets them with `just
  claude::herdr-hooks`, which runs `claude/herdr-hooks.jq` over the live
  `settings.json`: it removes every workmux hook command and adds the two herdr
  hooks unless they're already there, leaving machine-only hooks and every
  other key alone. It shows a diff and asks first (`FORCE=1` skips the prompt;
  it refuses without a terminal otherwise), keeps a timestamped `.bak-` copy,
  and rewrites in place so the 0600 mode survives. It is the one recipe that
  edits the live file: surgical, idempotent and confirmed, which is why it is
  allowed where re-adding or templating the file is not. `CLAUDE_SETTINGS`
  points it at a copy. `just doctor` flags a machine that still needs it.
  Tests: `script/tests/herdr-claude-hooks.test.sh`
- `add-worktree.sh` and `open-worktree.sh` default to claude when
  `~/.work_machine` exists and pi otherwise; `add-worktree.sh` takes
  `AGENT_KIND=claude|pi` to override that default. pi gets the same first
  message (`Read the task in $PROMPT_FILE ...`) and none of claude's flags or
  claude-oracle; its startup prompt is project trust, also
  reported as success. The `coordinator` and `worktree` skills start the same
  kind of agent as the one running them
- The `worktree`, `coordinator`, `merge` and `rebase` Claude skills drive herdr. Both
  dispatchers, the `fix-vuln` skill and `vln-dispatch`'s worker pool go through
  `add-worktree.sh`'s non-interactive inputs (`BRANCH`, `BASE`, `PROMPT_FILE`,
  `NO_FOCUS=1`, and `LABEL`, which names the new workspace: `fix-vuln` and the
  pool pass `VLN-NNNNN`), which also records
  `branch.<b>.herdr-base`, the branch `/merge` fast-forwards and `/rebase`
  targets (they fall back to `workmux-base`, for worktrees workmux made, then `main`). `/merge` ends by
  closing its own workspace, so a coordinator sees the agent go away and
  confirms the merge from git
- Testing from inside tmux: the outer tmux's vim-tmux-navigator eats
  `Ctrl-h/j/k/l` before herdr sees them. Drive herdr in a config-free server
  (`tmux -L test -f /dev/null new-session -d 'herdr --session test'`) and use
  `herdr --session`/`HERDR_SOCKET_PATH` to inspect it
- From inside herdr (an agent in a herdr pane), a nested herdr exits at once
  with "recursive descent denied". Start the test server with every `HERDR_*`
  variable unset (`env -u HERDR_ENV -u HERDR_SOCKET_PATH ... herdr session
  attach test`), and unset `HERDR_SOCKET_PATH` on the CLI calls too or they
  talk to the live server. `HERDR_CONFIG_PATH` on that start command loads a
  scratch config, so a binding can be driven end to end with `tmux -L test
  send-keys C-b <key>` before it is applied

## Neovim Configuration

- Self-managed on Neovim 0.12's native `vim.pack` — no plugin-manager framework (migrated off LazyVim June 2026)
- One plugin per file in `./nvim/lua/plugins/*.lua`; each returns `{ src, policy, priority?, config? }`:
  - `src`: full https URL (vim.pack passes it verbatim to `git clone` — no `owner/repo` shorthand)
  - `policy`: `{ mode = "commit" }` (default, 30-day delayed) / `"tag"` (delayed stable semver releases) / `"exempt"` (no delay; also the urgent-update escape hatch); optional `days = N` overrides the window
  - `priority`: lower runs `config()` earlier (colorscheme 10, mini-icons 14, snacks 15, treesitter 20, which-key 25, mason→lspconfig 30–32, blink 40, default 50)
  - `config()`: plain `setup()` calls + `vim.keymap.set` — NO lazy.nvim idioms (`dependencies`/`event`/`keys`/`cmd`/`build`/`opts` spec fields)
- Updates are delayed by first-observed timestamps: `./nvim/pins.json` is authoritative (GENERATED — never hand-edit); `./nvim/nvim-pack-lock.json` is vim.pack's derived lockfile; both must agree and travel in one commit (`just nvim::commit` enforces consistency)
- Update machinery: `./nvim/lua/pack/` (delay.lua pure core, gitops.lua git layer, loader.lua) + `./nvim/scripts/update.lua`; tests in `./nvim/tests/*_spec.lua`
- **Pulling new pins does not move installed plugins**: `vim.pack.add` ignores a changed `version` for a clone already on disk. `dfu` runs `nvim::update` on `dads-gaming-pc` only, so every other machine depends on `nvim::sync` (`./nvim/scripts/sync.lua`) to follow the pins. It never writes `pins.json`, and it refreshes treesitter parsers
- The updater MUST run with `-u NONE` — init.lua pre-registering vim.pack specs would freeze update targets (re-adds are no-ops)
- A plugin spec with no pin entry is a hard startup error; `just nvim::update` is the only path that creates pins (never fall back to branch tips)
- Adding a plugin: new spec file, then `just nvim::update` to bootstrap its delayed pin; removing: delete the spec file, then clean up pin/lockfile entries and the on-disk clone
- Plugin-bound keymaps live in that plugin's spec file; global keymaps in `./nvim/lua/config/keymaps.lua`; autocmds in `./nvim/lua/config/autocmds.lua`; which-key groups in `./nvim/lua/plugins/which-key.lua`
- nvim-treesitter pins the `main` branch (post-rewrite API — no module system); endwise and contextindent carry commented compat shims in their spec files; lspconfig.lua uses one pcall-guarded internal mason-lspconfig API (check on its pin bumps)
- Mason packages are NOT tracked by the repo, so dropping a tool/LSP from config leaves orphans on every other machine; `just nvim::mason-prune` reconciles them (runs as the last step of `nvim::update`). The authoritative "keep" set is assembled at runtime: `mason.lua`'s `ensure_installed` plus the Mason packages backing enabled servers in `lspconfig.lua`, both registered into `./nvim/lua/pack/mason_desired.lua` from their `config()`. The prune script (`./nvim/scripts/mason_prune.lua`) loads the FULL config (NOT `-u NONE`, unlike the updater) and refuses to run if any source failed to register (guards against over-deletion on a startup error)
- Lua: stylua format (2-space indent, 120 column width); requires Neovim 0.12+; updater needs `jq` and `git`

## Zsh Configuration

- Source state is `home/dot_config/zsh/`, deployed to `~/.config/zsh`. The
  `dot_zshrc`/`dot_zprofile` entries there become `~/.config/zsh/.zshrc` and
  `.zprofile`; `~/.zshenv` comes from `home/dot_zshenv` and is what points ZDOTDIR
  at the XDG location
- **`~/.config/zsh/.zshenv` is a symlink to `~/.zshenv`**
  (`symlink_dot_zshenv.tmpl`). `~/.zshenv` exports `ZDOTDIR`, and zsh reads
  `$ZDOTDIR/.zshenv` *instead of* `~/.zshenv` whenever ZDOTDIR is already set —
  so every nested shell (tmux panes, `zsh -c`, agents) reads the ZDOTDIR copy.
  The September 2026 migration off the symlink model left that path as a stale,
  unmanaged copy, which silently froze `.zshenv` for every non-top-level shell;
  the link keeps both readers on one file
- Zsh files are modular and stored in `home/dot_config/zsh/zshrc.d/`
- Using `zdharma-continuum/zinit` for zsh plugin support
- Custom functions go in `home/dot_config/zsh/functions/` with one function per file
- Custom completions go in `home/dot_config/zsh/completions/` following zsh-completions format
- Aliases go in `home/dot_config/zsh/zshrc.d/04-aliases.zsh`
- Naming convention for zshrc.d files: numeric prefix for load order (e.g., `02-functions.zsh`) (but only if load order is strictly required); unordered concerns use a bare name, as `machine.zsh` does
- Global aliases use suffix format (e.g., `alias -g G='| grep -E'`)
- History settings: large history size, ignore duplicates, share across sessions
- Use descriptive comments for functions and aliases
- Follow existing patterns for tool-specific configurations (each tool has its own file)
- NEVER recommend the forgit zsh plugin -- I hate it
- `~/.secrets` is sourced last by `.zshrc` and by `bashrc.d/10-secrets.bash`, and only
  when its mode (symlink followed) is exactly 600 or 400; otherwise both warn on
  stderr and skip it. zsh checks with `zstat`, bash with `find -L -perm` because
  `stat` flags differ between BSD and GNU. Keep the two guards in step
- Machine identity lives in `zshrc.d/machine.zsh`: `DOTFILES_MACHINE` (gcw vs
  other, detected from `/etc/workstation-startup.d`) and `WORK_MACHINE`, which is
  exported from the `~/.work_machine` flag file. That file is the source of truth
  for work-vs-personal — repo code tests the file (`[ -f ]` in
  `script/gem-cleanup` and in shell), never the exported variable, so the answer is the
  same in tmux popups, cron and other detached contexts. `touch` to enable, `rm`
  to disable; it is machine-local and nothing in the repo manages it

## Bash Configuration

- Standalone fallback config for when zsh isn't the shell in play: root/sudo
  shells, minimal or embedded Debian boxes, remote servers not managed by
  this repo. Deliberately has no plugin manager and makes no network calls
  at shell start
- bash 3.2+ compatible throughout (macOS ships a frozen bash 3.2 as
  `/bin/bash`) -- no associative arrays, no `mapfile`; anything bash-4+-only
  (`globstar`) is guarded behind a `BASH_VERSINFO` check
- `~/.bashrc` is a thin loader for `~/.config/bash/bashrc.sh`, which sources
  numbered modules from `~/.config/bash/bashrc.d/*.bash` in order (history,
  shell options/vi mode, env/Homebrew, aliases, prompt, completion, fzf,
  git, parachute, `~/.secrets`).
  `~/.bash_profile` sources `~/.profile` first (if present), then
  `~/.bashrc`, so macOS Terminal.app and SSH login shells pick up the config
  -- bash does not do this automatically the way zsh does. `~/.bashrc` has a
  re-entrancy guard (`BASH_RC_LOADED`) so this can't double-load the
  bashrc.d chain even though Debian/WSL2's `~/.profile` also sources
  `~/.bashrc` itself
- `~/.inputrc` carries readline tuning independent of bash itself, notably
  prefix-based history search on the arrow keys -- the closest vanilla
  equivalent to zsh-autosuggestions/history-substring-search without a
  plugin
- Every optional integration (oh-my-posh, fzf, bash-completion, Homebrew) is
  probed with `command -v` / `[[ -f ]]` and silently no-ops when absent, so
  the config degrades gracefully on a stripped-down box
- Scope is feel plus git. History, prompt, safety aliases, readline
  tuning and vi keybindings, and `08-git.bash` -- the zsh `g*`/`gh*`
  alias block ported over, since a missing `gs` or `gco` is exactly what
  makes a shell feel foreign. The `git com`/`fixup`/`main-branch` halves
  of `gcom`/`gfu`/`grim` need no porting; they are git-config aliases
  and already resolve in bash. `08-git.bash` also wires `__git_complete`
  onto the aliases (sourcing git's completion itself first, because
  bash-completion v2 lazy-loads it and leaves `__git_complete` undefined
  at shell start) so `gco <TAB>` offers branches, not filenames
- Still deliberately absent: fzf-git, and the kubectl/docker/terraform
  helpers from the zsh config
- Normal deployment is chezmoi, same as everything else. For a machine you
  don't want to (or can't) chezmoi-manage at all -- no git, no Homebrew, no
  repo checkout -- `bootstrap/bash-only.sh` fetches just these files
  straight from GitHub raw content and writes them into place, backing up
  anything already there first: `curl -fsSL
  https://raw.githubusercontent.com/ianchesal/dotfiles/main/bootstrap/bash-only.sh
  | bash`
- `bash-only.sh` also puts a marked guard block (`# >>> parachute sh->bash
  >>>`) at the top of `~/.profile`, for boxes whose login shell is `/bin/sh`
  with no `chsh` (Synology DSM, where DSM owns `/etc/passwd`). bash started as
  sh reads only `~/.profile`, so without it `~/.bash_profile` never runs; the
  block `exec bash -l`s interactive sh logins. It tests `$0`, not `shopt -o
  posix` -- bash enters POSIX mode only *after* reading startup files -- and is
  a no-op in real bash and non-interactive shells. `~/.profile` is **edited,
  never replaced** (Debian's skel copy carries PATH setup `~/.bash_profile`
  sources), and reruns swap the block in place. Tests:
  `script/tests/bash-only-profile.test.sh`
- `bashrc.d/09-parachute.bash` defines `parachute_update`, aliased to `dfu`
  in bash, which reruns `bash-only.sh`, `tmux-lite.sh` and `herdr-lite.sh` to update a
  parachute machine. It resolves main's commit hash through the GitHub API
  and fetches from that commit, because raw.githubusercontent.com caches
  branch URLs for minutes after a push and a rerun against `main` can lay
  down the old files. Both installers skip files that are already
  identical, so a rerun backs up only what actually changed. It refuses on a
  chezmoi-managed machine (a `chezmoi.toml` or `chezmoistate.boltdb` in the
  chezmoi config dir; `FORCE=1` overrides). **A new `bashrc.d` module must
  also be added to `BASHRC_D_MODULES` in `bash-only.sh`**, or parachute
  machines never receive it

## Git Configuration

- Source state is `home/dot_config/git/`, deployed to `~/.config/git`
- Main configuration in `config`, which ends with `[include] path = local`.
  That `local` file is **not tracked** — it is per-machine identity and overrides,
  so it is absent from the source state by design and exists only on the box
- Use descriptive git aliases that enhance workflow speed
- Git hooks stored in `hooks/` (`executable_pre-push` prevents pushing fixup
  commits)
- GitHub CLI configuration in `home/dot_config/gh/config.yml` with helpful aliases
- GitHub Dashboard config in `home/dot_config/gh-dash/config.yml` for PR
  management, with `config-work.yml` alongside it as a work-machine overlay
  (`include`s the base config, replaces `prSections` with
  `org:persona-id`-scoped ones); `executable_gh-dash.sh` in that same directory
  selects between them on the `~/.work_machine` flag and is what tmux
  `prefix + h` and the `ghd` alias invoke. Note `gh-dash/` is its own
  `dot_config` entry — it is **not** nested under `git/`
- Delta used for enhanced diffs with side-by-side display
- Conventions for commit messages: no fixup commits in pushed branches
- Git workflow relies heavily on custom aliases and integrations
- Repository configuration uses a rebase workflow with `autosetuprebase = always`

## SSH Configuration

- Private keys live **only** in 1Password (Private vault). Nothing in the repo or
  on disk holds a private key; `~/.ssh/*.pub` files are the public halves, used
  as `IdentityFile` so the agent knows which key to sign with
- `home/private_dot_ssh/private_config` → `~/.ssh/config` (0600). Public: LAN
  hosts (`192.168.1.x`), `github.com`, and a `Match exec "test -S
  ~/.1password/agent.sock" !exec "test -n \"$SSH_CONNECTION\" -a -S \"$SSH_AUTH_SOCK\""`
  block that sets `IdentityAgent`. Never make that unconditional:
  `IdentityAgent` overrides `SSH_AUTH_SOCK`, so a missing socket silently
  disables forwarded agents. The `!exec` half is the forwarded-agent exception:
  in an SSH session carrying a forwarded agent, that agent wins (1Password's
  approval prompt would otherwise hang on a console nobody sees)
- `Include config.d/*` is the first line. Host blocks that must not be published
  (public IPs, ports) are Secure Notes in 1Password tagged `ssh-config`; the
  title is the file name. `script/ssh-config-sync` (`just ssh::sync`, in the
  `update` fan-out) writes them with a `# managed by ssh-config-sync` header and
  only ever overwrites or prunes files carrying that header
- The sync skips (exit 0) without `op`, on a work machine or gcw, when `op vault get`
  (the sign-in probe; `op whoami` succeeds even when signed out) fails or exceeds 60s, and **on macOS over SSH** — the 1Password app's auth
  prompt appears on the Mac's display and `op` blocks on it forever
- `~/.ssh` deploys to **personal machines only** (`home/.chezmoiignore`), the one
  exception to "every config deploys everywhere"; `~/.1password` is likewise
  skipped on work/gcw boxes, and `zshrc.d/1password.zsh` does nothing there
- One agent path everywhere, `~/.1password/agent.sock`: native on Linux, a
  chezmoi `symlink_` to the group-container socket on macOS, and on WSL a
  `socat` + `npiperelay.exe` relay started by `zshrc.d/1password.zsh` under
  `flock`. `npiperelay.exe` is Windows-side (`winget install albertony.npiperelay`)
  and the Windows *OpenSSH Authentication Agent* service must be disabled
- Every key-auth host pins its key (`IdentityFile <name>.pub` + `IdentitiesOnly
  yes`); password hosts set `PubkeyAuthentication no`. With nine keys in the
  agent an unpinned host hits `MaxAuthTries`
- Pull a public key out of 1Password with `op item get '<title>' --vault
  Private --fields 'public key'` — not `op read`, whose references reject the
  `@` in titles like `ian@tranquility`
- Headless boxes worked on over SSH (tranquility) borrow the client's agent:
  their `Host` block sets `ForwardAgent yes` (per host, never `Host *` -- root
  on the far end can use a forwarded agent while you're connected), and they
  leave 1Password's own SSH agent **off**, since its approval prompt would land
  on a screen nobody watches. Panes all use the fixed path
  `~/.ssh/agent-forwarded.sock` (`zshrc.d/ssh-agent.zsh` exports it but never
  repoints a live link). Three things move the link: `_ssh_agent_claim` in
  `~/.zshenv`, when sshd itself started the shell (`$PPID` is the pid in the
  socket name), so a `herdr --remote` login takes over though it never reads
  `.zshrc`; `_ssh_agent_heal`, there and as a precmd hook, when the linked
  client has gone; and the `ssh-agent-here` function, by hand, which picks the
  connection that just carried the Enter key (`ss` `lastrcv`). **Never point
  the link at herdr's own `herdr.sock.agent`**: herdr keeps that on the first
  client for as long as it stays attached. Tests:
  `script/tests/ssh-agent-follow.test.sh`
- `known_hosts` and `authorized_keys` are machine-local; `private_dot_ssh` has no
  `exact_` prefix, so chezmoi leaves them and `config.d/` alone
- Two global skills drive the add-a-key / add-a-host flows end to end:
  `home/dot_claude/skills/ssh-new-key` (generate in 1Password, commit the `.pub`)
  and `ssh-new-host` (install + prove key auth, then place the block in
  `private_config` or an `ssh-config` note). Both refuse on work machines and gcw.
  Keep them in step with this section when the SSH layout changes

## AWS Configuration

- `home/private_dot_aws/modify_private_config.tmpl` → `~/.aws/config` (0600). Personal
  machines only: work machines and gcw keep their own `~/.aws` (SSO profiles),
  so `home/.chezmoiignore` skips it there, as it does `~/.ssh`
- **The repo owns only the `[default]` section.** The `modify_` entry runs
  `script/aws-config-default`, which replaces that section and passes every other
  profile through untouched: profiles are machine-local, because this repo is
  public and they name accounts and users. Never `chezmoi add` the file. Tests:
  `script/tests/aws-config-default.test.sh`
- `default` keeps no access key on disk. Its `credential_process` runs
  `~/bin/aws-1p` (`home/bin/executable_aws-1p`), which `op read`s the access key
  id and secret from a 1Password item (Private vault by default) and prints the
  JSON the AWS CLI expects. The path is templated from `.chezmoi.homeDir`
  because macOS and Linux homes differ
- `~/bin` itself is not owned: only `aws-1p` is in the source state, and `home/bin`
  has no `exact_` prefix, so other scripts there (and pi's `~/bin/pi` symlink)
  are left alone
- Same caveat as `ssh-config-sync`: on macOS over SSH, `op` blocks on the
  1Password app's auth prompt on the Mac's display, so an `aws` command in that
  session hangs
- `awscli` comes from `brew/Brewfile`

## Kitty Configuration

- Located in `.config/kitty` following XDG directory structure
- Main configuration in `kitty.conf` organized with fold markers for sections
- Theme management through include files (e.g., `include ./tokyonight_night.conf`)
- Multiple theme options available in the `themes/` directory
- Font configuration uses JetBrains Mono with appropriate size settings
- Terminal features: copy on select, shell integration, and hyperlink support
- Tab bar configuration with powerline style and custom tab titles
- Custom keyboard shortcuts for navigation and terminal management
- Cursor customization with beam shape
- Extended scrollback buffer (10,000 lines) for terminal history
- Remote control enabled for integration with other tools

## Oh My Posh Configuration

- Source state is `home/dot_config/ohmyposh/`, deployed to `~/.config/ohmyposh`.
  `ohmyposh.json` is the shell prompt; `claude.json` is a slim variant that
  `home/dot_claude/executable_statusline-command.sh` renders as the Claude Code
  status line
- JSON in the official schema, `"version": 4`. Segment settings live under
  `options` (the pre-v4 key was `properties`)
- VHS Era palette, plain colored text over two lines -- no powerline blocks or
  backgrounds. `docs/tools/ohmyposh.md` describes what each segment shows
- **Check an edit with `just ohmyposh::preview`, never a live shell.**
  oh-my-posh caches the config per shell session (`POSH_SESSION_ID`), so an
  open shell keeps drawing the old prompt after both an edit and a `chezmoi
  apply`; only a new shell (`exec zsh`) reloads it. The preview
  (`script/ohmyposh-preview`) renders the repo's copy with a fresh session id
  against throwaway git repos in every state the prompt distinguishes
- Inside a git repo the **git** segment draws the location (repo name +
  `.RelativeDir`) and the path segment hides itself via `.Segments.Contains
  "Git"`. `.Segments` only sees segments already rendered, so git must stay
  ahead of path in the block
- The path segment's `powerlevel` style abbreviates every folder to one letter
  when `max_width` is unset (`/tmp` drew as `t`), and drops the root `/` unless
  `display_root` is set. Keep both options
- `.UpstreamGone` is also true for a branch that never had an upstream, so it
  cannot flag a deleted remote branch -- don't build a marker on it
- `user@host` shows only over SSH or on the cloud workstation
  (`DOTFILES_MACHINE=gcw`, which also recolors the prompt lime)
- Language segments (`ruby`, `node`, `go`, `python`) each shell out for a
  version, but only in a directory holding that language's files: ~100ms in a
  project with all three of ruby/node/go, ~45ms in a plain repo
- Managed via Homebrew and upgraded by `brew::update` like any other formula (so
  `dfu` covers it). It was held back for years over breaking releases; if one
  lands, `brew pin oh-my-posh` holds it (`brew::update` skips pinned formulas)
  and `just ohmyposh::preview` is the check after an upgrade

## Claude Configuration

- Source state is `home/dot_claude/`, deployed to `~/.claude` — **not** under
  `.config/`. Claude Code does not honour XDG for its own directory, so this one
  config deliberately breaks the XDG pattern the rest of the repo follows
- Global memory file is `~/.claude/CLAUDE.md`, for persistent context across
  Claude Code sessions. Its source is `home/.chezmoitemplates/agent-instructions.md`,
  which `home/dot_claude/CLAUDE.md.tmpl` renders with `agent` = `claude`; pi's
  `~/.pi/agent/AGENTS.md` renders the same file with `agent` = `pi`. Sections only
  one agent can act on (the MacBook handoff, PRs you open / `watch-pr`, the
  Datadog example) sit behind `{{ if eq .agent "claude" -}}`. **Edit the shared
  template**, never the deployed files, and since `CLAUDE.md` is now a template,
  `chezmoi re-add` cannot capture a live edit to it. After an edit, `chezmoi
  --source "$(git rev-parse --show-toplevel)" cat ~/.claude/CLAUDE.md` shows the
  result; a `-}}` trims *all* whitespace after it, blank lines included
- Memory file maintains important context, preferences, and recurring tasks
- Structure memory file with clear section headers and descriptive content
- Memory file content should be concise and focused on high-value information
- Never include project-specific terminology, conventions, and preferences in the global memory file — those belong in the project's CLAUDE.md
- Document complex workflows that should be remembered across sessions
- Skills dividing line: skills for working *on this repo* (e.g.,
  `managing-nvim-plugins`) go in `.claude/skills/` at the repo root — project-scoped,
  outside the chezmoi source state, only loaded in this repo. Skills wanted in every
  session everywhere (e.g., `morning-startup`, `daily-wrap`) go in
  `home/dot_claude/skills/` — chezmoi source state, deployed to `~/.claude/skills/`
- Feedback on the morning-startup briefing is left as Notion comments on the Daily
  Startup pages and processed **manually** by the project-scoped `morning-feedback`
  skill: one reviewed edit per comment, general rules into `SKILL.md`, anything
  identifying into the machine-local `config.md`, then a commit, a scoped `chezmoi
  apply` and a reply on each comment. The briefing run itself never reads comments
- Global skills are **copied, not symlinked**. `~/.claude/skills` is a real directory,
  so a skill edited in the repo is not live until the next `chezmoi apply` — unlike
  `nvim/`, which is a `symlink_` entry and takes effect instantly. Editing a global
  skill is a two-step job: change it here, then apply. Conversely, editing one directly
  under `~/.claude/skills/` puts it out of sync with the repo and the next `chezmoi
  apply` silently overwrites it — `chezmoi re-add` captures such an edit instead
- The global `CLAUDE.md` makes claude start the `watch-pr` skill whenever it
  opens a PR, in any repo: it fixes failing checks and answers review
  threads until the PR merges or closes. Its waiter,
  `home/dot_claude/skills/watch-pr/executable_wait.sh` (deployed as
  `~/.claude/skills/watch-pr/wait.sh`), runs as a background Bash job so the
  harness wakes claude when it exits. It polls `gh` rather than using `gh event
  listen`, which has no event for top-level PR comments or for commit statuses
  (Buildkite). Skill scripts are linted by `just lint` through the
  `home/dot_claude/skills/*/executable_*.sh` glob. Tests:
  `script/tests/watch-pr-wait.test.sh`
- The global `fix-vuln` skill (`home/dot_claude/skills/fix-vuln/`) takes a VLN
  Jira ticket to Done: it fixes the straightforward ones, plans the rest with
  Ian, moves the ticket's status as it goes, and once it has confirmed the fix
  is deployed, closes the ticket and resolves any Claude Security finding
  behind it. All Jira work goes through the Atlassian MCP, with no token on
  disk, so its three scripts do only what must give the same answer every run:
  `ticket.sh` (argument, Jira
  URL or `vln-NNNNN` worktree to a ticket key), `cooldown.sh` (the 7-day
  release rule, checked against the npm, RubyGems and PyPI registries) and
  `lockx.sh` (every locked copy of a package, and the age of each lockfile
  entry a change adds, across npm, Yarn, pnpm, Bundler, uv and poetry
  lockfiles). Each ticket gets a herdr workspace labelled `VLN-NNNNN` through
  `add-worktree.sh`'s `LABEL`, and its PR is watched by `watch-pr` with the
  options for a calling skill. Design:
  `docs/superpowers/specs/2026-12-09-fix-vuln-design.md`. Tests:
  `script/tests/fix-vuln-ticket.test.sh`, `script/tests/fix-vuln-cooldown.test.sh`,
  `script/tests/fix-vuln-lockx.test.sh`
- The global `vln-dispatch` skill (`home/dot_claude/skills/vln-dispatch/`) is
  `fix-vuln`'s board dispatcher, run by hand (`/vln-dispatch`; model
  invocation is off). Claude reads Ian's open VLN tickets through the Atlassian
  MCP, sorts each into queue, adopt (a `vln-NNNNN` worktree or PR already
  exists), manual or skip, asks how many workers to run at once, and hands the
  board to `pool.sh`. That bash script runs in a side pane named `vln-pool` and
  never touches Jira: every 60s it starts a `fix-vuln` worker per free slot
  (one per repo at a time, through `add-worktree.sh` with `NO_FOCUS=1`), reads
  herdr and `gh` to see where each one is, and redraws an at-a-glance view. A
  slot frees when the worker's PR merges or the worker records how it stopped
  (`pool.sh outcome`, the "Pool workers" rule in `fix-vuln`). Workers' questions
  stay in their own `VLN-NNNNN` workspaces and are never relayed. State lives in
  `${XDG_STATE_HOME:-~/.local/state}/vln-dispatch` (`VLN_DISPATCH_STATE`
  overrides it); `pool.sh status` says whether a pool is running. Design:
  `docs/superpowers/specs/2026-12-11-vln-dispatch-design.md`. Tests:
  `script/tests/vln-dispatch-pool.test.sh` (fakes for herdr, `gh` and
  `add-worktree.sh`)
- There is no `claude/skills/` directory; `claude/` at the repo root holds only
  `apt-claude.sh`, `herdr-hooks.jq` (the filter behind `just
  claude::herdr-hooks`) and `plugins`
- `claude/plugins` lists the Claude Code plugins every machine should have, as
  `<plugin>@<marketplace> <marketplace source>`. `claude plugin install` is
  machine-local, so `just claude::install-plugins` fills in what's missing and
  `just doctor` reports it. Plugins added on claude.ai sync by account and don't
  belong in the list. Removing a line uninstalls nothing. Tests:
  `script/tests/claude-install-plugins.test.sh`
- `~/src/handoff` (the agent-to-MacBook handoff dir the global `CLAUDE.md`
  describes) is guaranteed by `home/src/private_handoff/.keep`: chezmoi creates
  the dir `0700` on every machine and recreates it if deleted, but never deploys
  the `.keep` itself. Neither level is `exact_`, so other `~/src` checkouts and
  the dir's contents are left alone; syncing it between machines is not
  chezmoi's job
- **mutagen syncs `~/src/handoff`** between the MacBook and the cloud
  workstation. The session (`handoff`, label `dotfiles=handoff`, two-way-safe)
  lives in the **Mac's** mutagen daemon; the workstation runs only the agent
  mutagen copies over ssh. Beta is `gcw:~/src/handoff`, where `gcw` is the
  machine-local ssh alias for the `p workstation ssh` tunnel
  (127.0.0.1:65432) -- it is in the Mac's unmanaged `~/.ssh/config`, not this
  repo. The zsh function `handoff-sync` ensures the session (resume if it
  exists, else create), and `gcw` runs `handoff-sync --wait` in the background
  on every call, logging to `~/.local/state/handoff-sync.log`. `--wait` is
  needed because `mutagen sync create` fails on an unreachable endpoint; once
  created, the daemon reconnects by itself whenever the tunnel returns. A
  `zsystem flock` keeps two waiters from racing to create duplicate sessions.
  Status and conflicts: `mutagen sync list handoff`. Tests:
  `script/tests/handoff-sync.test.sh`. `mutagen` is a macOS-only Brewfile entry
  from the `mutagen-io` tap (trusted per-formula in `brew/trusted`)
- `~/.claude/settings.json` is seeded by
  `home/dot_claude/create_private_settings.json` and then never touched again
  (`create_` = write if absent). The live file is not tracked — it is per-machine
  state and on work machines carries persona/allowedTools config that must never
  be committed
- **The tracked seed is itself the curated set of portable defaults.** There is no
  separate skeleton file and no `claude-settings` skill; both were retired in
  September 2026 once the seed and the skeleton had converged on the same content.
  To change the defaults, hand-edit `create_private_settings.json`
- **Never `chezmoi re-add ~/.claude/settings.json`.** The live file carries
  `allowedTools`, `enabledPlugins`, `env`, `extraKnownMarketplaces` and
  `feedbackSurveyState` on top of the seed — machine-local keys, and `env` plus
  `allowedTools` are exactly what this public repo must not publish. Editing the
  seed by hand is the only safe direction
- `create_` will **not** update a machine that already has a `settings.json`, and
  templating does not change that (verified: `create_` + `.tmpl` leaves an
  existing file alone even under `chezmoi apply --force`). Improved defaults
  therefore reach fresh machines only; to re-seed an existing one, delete
  `~/.claude/settings.json` and apply. If that ever needs to be automatic, the
  primitive is `modify_` — its script receives the current file on stdin — not a
  template
- The zsh completion spec (`~/.config/zsh/completions/_claude`) is deliberately
  **not** in the source state. `script/gen-claude-completions.py` writes it
  straight to the live dir, because the spec is parsed from the locally
  installed `claude --help` and is therefore per-machine: tracking it left the
  repo dirty after every version bump, and `chezmoi apply` on a second machine
  then overwrote its correct spec with the first machine's. Same category as the
  `_kubectl` spec `zshrc.d/kubernetes.zsh` caches at runtime. It survives
  `chezmoi apply` because `home/dot_config/zsh/completions/` carries no
  `exact_` prefix, and it is on fpath already. `just claude::update`
  regenerates it on a version change and calls the script with `--if-missing`
  to seed a machine that has none, so a fresh box gets one without a manual
  step. The script honours `ZDOTDIR` and owns the destination path — don't
  duplicate it in a recipe
- Work-specific Claude config stays **out of the source state**, because this
  repo is public. `~/.claude/oracle-gateway.json` (the `--settings` file that
  points Claude Code at Persona's Anthropic proxy) was tracked until September
  2026 and is now machine-local and unmanaged — same category as
  `settings.json` above. It holds no secret, but the internal hostname isn't
  worth publishing, and it's inert on a personal machine. Copy it by hand to a
  new work box; don't `chezmoi add` it back
- In interactive zsh, `claude` is a function (`zshrc.d/ai.zsh`) that runs
  `claude-oracle` when `~/.work_machine` exists and the plain binary otherwise.
  On a work machine with no `claude-oracle` it refuses rather than fall back to
  the direct API. `claude-direct` (same file) is the way around the gateway on
  purpose: it unsets the gateway env (`ANTHROPIC_BASE_URL`, `ANTHROPIC_MODEL`,
  `ANTHROPIC_CUSTOM_HEADERS`, `ENABLE_TOOL_SEARCH`) before `command claude`,
  because claude exports its `--settings` env to children and a bare `command
  claude` run from inside an Oracle session inherits it. Non-shell launchers (herdr's
  `agent start --kind claude`) never see the function, which is why
  `add-worktree.sh` types `claude-oracle` into the pane itself

## Pi Configuration

- `pi` is `@earendil-works/pi-coding-agent`, a Node CLI coding agent. Recipes in
  `just/pi.just`; the one-shot cleanup is `script/pi-purge-legacy`. The
  user-facing setup and overview is `docs/tools/pi.md`
- **Installed and updated by pi's own installer** since October 2026 (`curl
  -fsSL https://pi.dev/install.sh | sh`, which `just pi::install` wraps). It is
  a managed install: `~/.pi/agent/install/releases/<version>` with every
  dependency pinned by a lockfile, `current-version` naming the live one, a
  launcher at `~/.pi/agent/bin/pi`, and a symlink to that launcher in the first
  of `~/bin` / `~/.local/bin` on PATH -- `~/bin` here, since `03-env.zsh` always
  adds it. `pi update` swaps releases in place and keeps the previous one.
  Uninstalling is the installer's job too: `just pi::install`, then `u` at its menu
- **Deliberately not asdf-managed**, twice over. As an npm global pi lived
  inside one node version's tree, so every repo whose `.tool-versions` pinned a
  different node lost the command (`No version is set for command pi`); the
  managed install sits outside every node tree, which ends that. But a release's
  bin is still `#!/usr/bin/env node`, so left alone pi runs on whatever node
  asdf picks per directory -- and dies with `No version is set for command node`
  in any repo whose pinned node isn't installed (persona-web and persona-scanner
  when the installer landed)
- **`~/.local/share/pi-node/current` pins the interpreter.** The launcher puts
  its `bin/` at the front of PATH whenever it holds a `node`; it is where the
  installer drops a standalone node on a box that has none. `just
  pi::link-node` points it at Homebrew's `node` (a `brew/Brewfile` entry)
  through `$(brew --prefix)/opt/node`, so the link survives brew upgrades, and
  `pi::install` and `pi::update` both run it. The link is **machine-local and
  untracked** -- brew's prefix differs between macOS and Linux -- so don't
  `chezmoi add` it
- **The cost: pi's children see brew's node too.** The launcher exports that
  PATH, so commands pi's bash tool runs in a repo get brew's `node`/`npm` ahead
  of the repo's asdf pin. Accepted on purpose: the alternative was pi failing to
  start in any repo whose pinned node isn't installed. A wrapper of our own at
  `~/bin/pi` naming brew's node outright (what the old layout did) would keep
  children on asdf, but the installer refuses to reinstall or uninstall over a
  pi it doesn't recognise, and the wrapper would depend on pi's internal
  `releases/` layout
- Installation is **on demand** -- `just pi::install`, never a `run_once_*`
  script (a new one of those fires on every existing machine at its next apply)
  and not part of `install-runtimes`. `just pi::update` no-ops quietly when pi
  is absent, the same way `rust::update` does, so it is safe in the fan-out on a
  box that never installed it. On a box still on the old npm-prefix layout it
  no-ops with a pointer to `just pi::install`, and `just doctor` warns
- `pi::update` is `pi update --all --no-approve`: pi and its extensions in one
  pass. The old layout drove `npm install` itself because pi's updater then
  installed wherever `~/.npmrc` pointed; the managed updater installs into its
  own `releases/`, so self-update is now the right path. `--no-approve` keeps a
  repo's `.pi/` settings out of a global update, and stdin is closed so `dfu`
  cannot stall on a prompt
- **The installer refuses to replace a pi it doesn't own** (`Managed install
  refused to replace Pi at ... Uninstall it first`), and the old generated
  wrapper is one. `pi::install` therefore runs `pi-purge-legacy` first whenever
  `~/.local/bin/pi` is a regular file
- `just pi::purge-legacy` is a one-shot for a machine that still carries an old
  arrangement. It sweeps **every** asdf node version (not just the one pi landed
  in), the `~/.asdf/shims/pi` shim, the `~/.npm-global` copy, and the brew-node
  layout: the `~/.local/share/pi` prefix and the `~/.local/bin/pi` wrapper --
  unless that path is the installer's own entrypoint symlink. It never touches
  `~/.pi/agent`. `~/.npm-global/bin` and the asdf shims sit ahead of `~/bin` on
  PATH, so a leftover there silently shadows the managed install
- **The purge refuses while any pi is running.** pi renames its own process to
  `pi`, so a `ps | grep node` sweep cannot see it, and it does not die when its
  files are deleted -- the bundle is already resident but the lazily imported
  chunks and native addons are not, so the session breaks minutes later on
  whatever it reaches for next. A managed pi looks the same by name, so quit pax
  sessions first. `FORCE=1` overrides, loudly

- **Personal machines only.** pi runs on a personal OpenRouter key, so
  `home/.chezmoiignore` keeps `~/.pi` off work machines and the cloud
  workstation, `pi::install` refuses there (`_personal`), `pi::update` no-ops
  and `just doctor` skips the section
- **The OpenRouter key is `OPENROUTER_API_KEY`, exported from `~/.secrets`** (the
  machine-local, 0600 file `.zshrc` sources last), copied there by hand from the
  1Password item. It was a `!op read` command in `auth.json` first, and that was
  dropped in December 2026: `op` needs a signed-in session, which on Linux/WSL
  lives in one shell's environment and lapses after 30 idle minutes, and herdr
  panes inherit the server's frozen environment so they never see it. pi reads
  the variable at startup, so a running session keeps working for hours. pi
  prefers a stored `auth.json` credential over the variable, so **never `/login
  openrouter`** on these machines; `just doctor` warns if `auth.json` grows an
  `openrouter` entry, and also if `~/.secrets` lacks the variable (it checks
  presence, never prints the value)
- **Settings: the repo owns some keys, pi owns the file.** pi rewrites
  `~/.pi/agent/settings.json` itself (`pi install`, `/settings`), so it is not in
  the source state whole. `pi/settings.json` holds the keys the repo owns --
  `defaultProvider`, `defaultModel`, `enabledModels` (the `Ctrl+P` cycle) and
  `retry` (14 attempts, about 10 minutes with pi's default exponential backoff) -- and
  `modify_settings.json.tmpl` runs `script/pi-config settings` on every apply:
  those keys replace the live ones, every other key is left as pi wrote it, and
  an unchanged file is echoed byte for byte so `chezmoi diff` stays quiet. A
  change made to an owned key inside pi (`/settings`, `/scoped-models`) is
  reverted on the next apply; change it here. Tests:
  `script/tests/pi-config.test.sh`
- **Third-party skills are pinned to release tags** in the repo-owned
  `packages` key of `pi/settings.json`, as git sources pi clones into
  `~/.pi/agent/git/github.com/<owner>/<repo>` and installs at its next start
  (or `pi update --extensions`). superpowers is a real pi package (its
  extension injects `using-superpowers` and maps Claude tool names to pi's).
  mattpocock/skills has no pi manifest, so the package entry filters it to
  `skills/engineering/*` and `skills/productivity/*` -- exactly the Claude
  plugin's set; unfiltered it also loads its in-progress, misc and
  Claude-Code-only skills
- **impeccable is vendored, not a package.** Its pi skill and design hook live
  under `.pi/`, which package discovery never reads, and a full clone is 1.2 GB
  (990 MB of history). `pi/vendor` pins a tag and `script/pi-vendor` (`just
  pi::vendor`) keeps a shallow, blobless, sparse checkout of just `.pi/` at
  `~/.pi/agent/vendor/impeccable` (4 MB); the `skills`/`extensions` keys in
  `pi/settings.json` point pi at it (user-settings paths resolve from the agent
  dir). It compares checkouts by commit, because impeccable tags one commit
  `skill-v*` and `cli-v*` at once. It never deletes: a stale or foreign
  directory is reported. Tests: `script/tests/pi-vendor.test.sh`
- **Pins move only through `script/pi-pins`**, which offers the newest
  published, non-prerelease GitHub release in the pin's tag family
  (`skill-v*` never jumps to `cli-v*`) that is at least 7 days old
  (`PI_PINS_DELAY_DAYS`), and never moves a pin backwards. The repo-scoped
  `bumping-pi-pins` skill wraps it with a release-note and extension-diff
  review, a mattpocock filter check against its `.claude-plugin/plugin.json`,
  and a `just pi::skills` before/after comparison. Tests:
  `script/tests/pi-pins.test.sh`. The Claude Code copies of the same skills come
  from plugin marketplaces and are not pinned
- `just pi::skills` asks a headless `pi --mode rpc` for `get_commands`; pi
  answers before it notices stdin closed, so it needs no sleep. It runs from
  `/` so a project's `.pi`/`.agents` skills don't leak into the list. The
  global gitignore ignores `/.pi/`, so a test that commits a `.pi/` fixture
  needs `-c core.excludesFile=/dev/null`
- **Ian's own dev skills are shared, not copied.** One source stays in
  `home/dot_claude/skills/`; the repo-owned `skills` key in `pi/settings.json`
  points pi at the deployed `~/.claude/skills/<name>` for `coordinator`,
  `dependabot`, `merge`, `open-pr`, `rebase`, `spec-review`, `watch-pr` and
  `worktree`. The journal, briefing, work and VLN skills stay off the list.
  Skills are written to run in both: pi ignores `allowed-tools`, `context`,
  `agent` and `argument-hint` without warning, but **does not substitute
  `$ARGUMENTS`** (only its prompt templates do; a skill's arguments arrive as
  text after it), so each skill that reads arguments says so. Where the two
  differ the skill names both (`watch-pr`'s waiter, `(via Claude)`/`(via pi)`,
  `spec-review`'s fresh context)
- **This repo's own skills** reach pi through `.agents/skills/` at the repo
  root, which pi discovers once the project is trusted: one symlink per dev
  skill into `.claude/skills/` (`bumping-pi-pins`, `managing-nvim-plugins`),
  so `morning-feedback` stays Claude-only. pi follows per-skill and
  whole-directory symlinks alike
- **Three extensions of our own** deploy to `~/.pi/agent/extensions/`:
  - `herdr-subagent` registers a `subagent` tool (the name superpowers'
    subagent workflows look for). In herdr each task becomes a pi in a pane
    beside the caller (first to the right, the rest stacked under it), started
    with `herdr agent start --kind pi` and prompted with a brief file that asks
    for a report file; the tool returns the report and closes the pane, or
    keeps the pane and returns its screen when the agent is `blocked` or wrote
    no report. `background: true` returns once the agent is prompted (the PR
    watcher). Its parent-owned monitor waits without the tool call's abort
    signal, then preserves a non-empty report and closes the pane after `done`
    or `idle` only when herdr confirms the report-path notification was shown.
    Otherwise it labels the pane `report ready` and keeps it; failures get a
    durable attention label. Blocked, failed, and incomplete agents keep their
    panes. This cleanup lasts only while the launching pi session remains alive,
    and a pause for input ends that watcher's automatic cleanup. Outside herdr
    it runs `pi -p --no-session` instead. A prompt
    that finishes inside herdr's five-second activity window comes back
    `agent_prompt_stalled`, which is read as settled, not failed. Logic in
    `core.ts` (no pi imports, erasable TypeScript only); tests:
    `script/tests/pi-extensions.test.sh`, node's test runner against a
    fake herdr and pi, skipped on a node without type stripping
  - `herdr-context` adds the pane IDs and `~/.pi/agent/herdr-context.md` (the
    shared policy, pi's render) as a `herdr_context` system-prompt section
    inside herdr, and registers nothing outside it. A section rather than a
    replaced prompt, so pi's prompt cache holds
  - `herdr-status` gives pi Claude's STATUS.md sidebar: after a successful
    `write`/`edit` of a `STATUS.md` it runs the deployed
    `~/.claude/hooks/herdr-status.sh` with the same JSON on stdin and
    `HERDR_STATUS_AGENT=pi`, so the hook stays the one implementation.
    Inside herdr only
- `herdr integration install pi` (herdr's state-reporting extension,
  `~/.pi/agent/extensions/herdr-agent-state.ts`) is machine-local and run by
  hand per machine, like claude's; `just doctor` warns when it is missing,
  and when a skill `pi/settings.json` shares from `~/.claude/skills` is absent.
  The subagent tool's waits depend on herdr seeing pi's working/idle state
- Global instructions: `~/.pi/agent/AGENTS.md`, rendered from the same template
  as `~/.claude/CLAUDE.md` (see Claude Configuration)

## Rust Configuration

- Managed by `rustup` (the canonical Linux/macOS installer), not Homebrew or apt
- Recipes in `just/rust.just`; shell integration in `zsh/zshrc.d/rust.zsh`
- Installed with `--no-modify-path` so the installer never edits the managed `.zshrc`; `rust.zsh` sources `~/.cargo/env` instead to put `~/.cargo/bin` on PATH
- `just rust::install` is idempotent — it detects an existing rustup (on PATH or in `~/.cargo/bin`) and skips the installer
- Removing the toolchain is deliberately never automatic; use the explicit `just rust::uninstall`
- `just install-runtimes` runs `rust::install` before `asdf::install`: ruby-build only compiles YJIT/ZJIT into Ruby when a Rust toolchain exists at build time. `asdf::install` also shells back through the root justfile to enforce that ordering on its own, because a just module cannot depend on a sibling module's recipe

