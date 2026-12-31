# Tokyo Night pi theme

## Intent

Give pi a fixed custom theme that matches the Tokyo Night colors already used by Kitty, including pi's HTML exports.

## Goals

- Deploy a complete, valid pi theme through chezmoi.
- Use the exact accent, text, syntax, and status colors from `home/dot_config/kitty/tokyonight_night.conf`.
- Enable the theme automatically through the repo-owned pi settings.
- Preserve unrelated machine-local pi settings.

## Non-goals

- Changing Kitty, other terminal themes, or pi's light/dark automatic-selection behavior.
- Replacing pi's built-in themes or adding theme-switching machinery.
- Introducing new palette colors when a suitable Kitty palette color already exists.

## Constraints

- Kitty's active background is `#000000`; `#1a1b26` appears only in an upstream comment and is available for panel surfaces.
- Pi themes must conform to the installed theme schema and use `~/.pi/agent/themes/tokyonight-night.json` for active-theme hot reloads.
- `pi/settings.json` contains only repo-owned keys; `script/pi-config settings` merges them into the live file without replacing pi-owned settings.
- Personal machines only: existing chezmoi ignore rules keep `~/.pi` off work machines and the cloud workstation.

## Approaches

1. **Custom direct-hex theme — selected.** Add a chezmoi-managed theme and set `theme` in `pi/settings.json`. This pins every UI role and HTML export color to the approved palette.
2. **Keep `system`.** It already follows the terminal palette, but adjusts colors for contrast and does not provide a fixed custom theme or equivalent HTML export styling.
3. **Derive colors with OKHSL.** This could produce coordinated tints, but would move away from the exact Kitty hex palette without improving the requested match.

## Design

Add `home/dot_pi/agent/themes/tokyonight-night.json` with `name: tokyonight-night` and `appearance: dark`.

Use foreground `#c0caf5`, secondary text `#a9b1d6`, and dim text `#545c7e`. Use blue `#7aa2f7` for accents and highlighted borders, purple `#bb9af7` for keywords and labels, cyan `#7dcfff` for syntax, green `#9ece6a` for strings and success, red `#f7768e` for errors and removals, yellow `#e0af68` for warnings, and orange `#ff9e64` for numbers and maximum-thinking accents.

Use `#1a1b26`, `#292e42`, and `#283457` for panels, messages, and selections while leaving the terminal's black background unchanged. Set explicit black/dark HTML export backgrounds.

Add `"theme": "tokyonight-night"` to `pi/settings.json` so the next chezmoi apply enables it without disturbing unrelated live settings.

## Verification

Validate JSON syntax and the installed pi theme schema, exercise the existing pi config tests, render the theme and merged settings through chezmoi, then apply only `~/.pi` and confirm the live files. A visual check in a fresh pi session is the final appearance check.

## Builder discretion

Choose the exact mapping of palette colors to individual theme roles within the approved design. No further product decisions are required.
