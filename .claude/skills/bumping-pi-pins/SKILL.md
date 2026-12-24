---
name: bumping-pi-pins
description: Move this repo's pinned third-party pi skills and extensions (superpowers, mattpocock/skills, impeccable) to newer releases, never one less than 7 days old. Use when Ian asks to update, bump or refresh pi's skill pins, or `just pi::outdated` shows a candidate.
---

# Bump pi's third-party pins

The pins live in `pi/settings.json` (`packages`: git sources `@<tag>`) and
`pi/vendor` (impeccable: a sparse checkout of one tag). `script/pi-pins` owns the
7-day rule: it only ever offers a published, non-prerelease release that has
been out at least 7 days, in the same tag family, newer than the pin. Never pick
a tag by hand, and never edit a pin to skip the delay.

## 1. See what can move

```bash
just pi::outdated
just pi::skills >"${TMPDIR:-/tmp}/pi-skills-before.txt"   # what pi loads now, for step 4
```

No candidate anywhere: say so, with the newest release and its age per pin, and
stop.

## 2. Review each candidate before moving it

For every candidate, read every release between the current pin and the
candidate, not just the last one:

```bash
gh release list -R <owner>/<repo> --limit 30
gh release view <tag> -R <owner>/<repo>
gh api repos/<owner>/<repo>/compare/<current>...<candidate> --jq '.files[].filename'
```

Flag, per pin:

- **Extension code changed.** Extensions run inside pi's process with Ian's
  permissions: superpowers' `.pi/extensions/`, impeccable's
  `.pi/extensions/impeccable-design-hook/`, or any new `extensions/` or `pi.extensions`
  entry in a `package.json`. Read the diff of those files.
- **New dependencies** in a `package.json` (pi runs `npm install` for git
  packages), or install scripts.
- **Skills added, removed or renamed.** A removed skill that another of Ian's
  skills names is a break.
- **mattpocock/skills only:** pi loads `skills/engineering/*` and
  `skills/productivity/*` (the filter in `pi/settings.json`) so it matches the
  Claude plugin. Compare against `.claude-plugin/plugin.json` at the candidate
  tag:
  `gh api 'repos/mattpocock/skills/contents/.claude-plugin/plugin.json?ref=<tag>' -H 'Accept: application/vnd.github.raw' | jq -r '.skills[]'`.
  If the plugin now lists a skill outside those two directories, or drops a
  whole directory, propose the filter change.

If anything is flagged, show Ian the findings and wait for his go-ahead. With
nothing flagged, carry on and report the summary at the end.

## 3. Move the pins

```bash
script/pi-pins bump                 # every candidate
script/pi-pins bump obra/superpowers # or only the named ones (owner/repo, or a pi/vendor name)
```

An urgent fix less than 7 days old moves only on Ian's explicit say-so, with
`PI_PINS_DELAY_DAYS=0 script/pi-pins bump <pin>`, and the commit message says
why the delay was skipped.

## 4. Check it on this machine

Personal machines only (pi is gated off work machines):

```bash
just test-scripts && just lint
chezmoi --source "$(git rev-parse --show-toplevel)" apply --error-on-conflict ~/.pi
just pi::vendor
pi update --extensions </dev/null
just pi::skills | diff "${TMPDIR:-/tmp}/pi-skills-before.txt" -
```

Compare with the list from step 1. A skill that disappeared without a release
note saying so is a problem to report, not to paper over.

## 5. Commit

One commit, subject `Bump pi pins: <repo> <old> -> <new>, ...`, body
summarizing what each release changed and anything flagged in step 2. Don't
push unless Ian asks.

The Claude Code copies of these skills come from plugin marketplaces
(`claude/plugins`, or the claude.ai account for superpowers) and are not pinned,
so this skill moves pi only.
