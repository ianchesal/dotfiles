# Tokyo Night Pi Theme Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy and enable a custom pi theme using the exact Kitty Tokyo Night palette.

**Architecture:** Add one standalone JSON theme to pi's chezmoi source state and select it through the existing repo-owned settings merge. Validate the completed theme with pi's own resource loader before a scoped chezmoi preview and apply.

**Tech Stack:** JSON, pi 1.12.0 theme schema/RPC loader, chezmoi, jq, bash

**Spec:** `docs/superpowers/specs/2026-12-31-tokyonight-pi-theme-design.md`

## Global Constraints

- Use exact hex colors from `home/dot_config/kitty/tokyonight_night.conf`; do not introduce substitute hues.
- Keep Kitty's active `#000000` background and use `#1a1b26`, `#292e42`, and `#283457` only for surfaces.
- Deploy the theme as `~/.pi/agent/themes/tokyonight-night.json` with matching `name` and no `/` in the name.
- Preserve unrelated live pi settings through `script/pi-config settings` and keep the existing personal-machine chezmoi ignore behavior.
- Preview with `chezmoi --source "$(git rev-parse --show-toplevel)" diff --recursive ~/.pi` before applying the same scoped target; explicit directory diffs are otherwise non-recursive.

## Review Focus

- Missing, misspelled, or additional color roles must be rejected by pi's own loader (Task 1, Step 3).
- Broken variable references or circular references must be rejected by pi's own loader (Task 1, Step 3).
- The black page, dark cards, and exact Kitty accent values must survive both source and deployed JSON (Task 1, Steps 3 and 6).
- Adding `theme` must not remove pi-owned or machine-local settings (Task 1, Steps 4 and 5).
- The source file must land at pi's active-user-theme path so future edits hot-reload (Task 1, Step 6).

---

### Task 1: Add and activate the Tokyo Night theme

**Files:**
- Create: `home/dot_pi/agent/themes/tokyonight-night.json`
- Modify: `pi/settings.json`
- Test: `script/tests/pi-theme.test.sh` and `script/tests/pi-theme.test.mjs` (direct pi schema/loader validation and negative controls)
- Test: `script/tests/pi-config.test.sh` (existing regression suite; no changes required)

**Interfaces:**
- Consumes: Kitty's hex palette and pi 1.12.0's `theme.schema.json`.
- Produces: A custom theme named `tokyonight-night`, selected by the top-level `theme` key in the merged pi settings.

- [x] **Step 1: Run the pre-implementation check**

Run `test -f home/dot_pi/agent/themes/tokyonight-night.json`.

Expected: FAIL because the theme has not been created yet.

- [x] **Step 2: Create the complete theme**

Set `$schema` to `https://pi.dev/schemas/theme.schema.json`, `name` to `tokyonight-night`, and `appearance` to `dark`.

Define these exact variables from the Kitty file: `background=#000000`, `surface=#1a1b26`, `panel=#292e42`, `selection=#283457`, `dark=#16161e`, `text=#c0caf5`, `muted=#a9b1d6`, `dim=#545c7e`, `border=#414868`, `blue=#7aa2f7`, `purple=#bb9af7`, `cyan=#7dcfff`, `teal=#73daca`, `green=#9ece6a`, `red=#f7768e`, `yellow=#e0af68`, and `orange=#ff9e64`.

Assign every required schema role using variables:

- General: `accent=blue`, `border=border`, `borderAccent=blue`, `borderMuted=panel`, `success=green`, `error=red`, `warning=yellow`, `muted=muted`, `dim=dim`, `text=text`, `thinkingText=muted`.
- Selection/fullscreen: `selectedBg=selection`, `scrollbarTrack=panel`, `scrollbarThumb=dim`, `searchMatchBg=yellow`, `searchMatchText=dark`.
- Messages: `userMessageBg=selection`, `userMessageText=text`, `customMessageBg=panel`, `customMessageText=muted`, `customMessageLabel=purple`.
- Tools: `toolPendingBg=dark`, `toolSuccessBg=surface`, and `toolErrorBg=selection` keep all states distinct; `toolTitle=text`, `toolOutput=muted`.
- Markdown: `mdHeading=blue`, `mdLink=teal`, `mdLinkUrl=muted`, `mdCode=purple`, `mdCodeBlock=green`, borders/rules=`border`, quotes=`muted`, bullets=`purple`.
- Diffs: added=`green`, removed=`red`, context=`muted`.
- Syntax: comments=`dim`, keywords=`purple`, functions=`blue`, variables/types/operators=`cyan`, strings=`green`, numbers=`orange`, punctuation=`muted`.
- Thinking levels, in increasing order: `dim`, `muted`, `cyan`, `blue`, `purple`, `red`, `orange`; `bashMode=green`.
- HTML export: `pageBg=background`, `cardBg=dark`, `infoBg=selection`.

- [x] **Step 3: Validate structure, palette, and pi loading**

Run `script/tests/pi-theme.test.sh`. It installs pi's real JSON validator, loads the source theme, rejects missing/additional/misspelled roles and missing/circular variable references in scratch variants, and asserts the exact palette, export backgrounds, and distinct tool-state surfaces. It skips only when node or the managed pi installation is unavailable.

Expected: all direct-loader tests pass, including the negative controls.

- [x] **Step 4: Enable the theme and run repository tests**

Add the top-level JSON entry `"theme": "tokyonight-night"` to `pi/settings.json` without changing any other entries.

Run `script/tests/pi-config.test.sh` and `just lint`.

Expected: all pi-config tests and lint checks pass.

- [x] **Step 5: Preview the scoped deployment**

Run `chezmoi --source "$(git rev-parse --show-toplevel)" diff --recursive ~/.pi`.

Expected: only the new theme and the addition of the managed `theme` setting; no unrelated live setting is removed or changed.

- [x] **Step 6: Apply and verify the live resources**

Run `chezmoi --source "$(git rev-parse --show-toplevel)" apply --recursive ~/.pi`.

Verify that `~/.pi/agent/themes/tokyonight-night.json` is identical to the source theme and that `jq -r .theme ~/.pi/agent/settings.json` prints `tokyonight-night`. Repeat Step 3's pi loader check against the deployed theme.

- [x] **Step 7: Commit the implementation**

```bash
git add home/dot_pi/agent/themes/tokyonight-night.json pi/settings.json docs/superpowers/plans/2026-12-31-tokyonight-pi-theme.md
git commit -m "feat: add Tokyo Night pi theme"
```
