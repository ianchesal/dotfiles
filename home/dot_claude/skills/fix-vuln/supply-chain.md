# Supply-chain (SCSM) tickets

Read this with `SKILL.md`; "step N" means a step there. Every command below was
run once against the real service, a real lockfile or the tool's `--help` when
this file was written (December 2026). Anything marked **unverified: check
before use** was not: read its `--help` before you rely on it.

Conventions:

- Run commands from the root of the ticket's worktree; lockfile paths are the
  ones the ticket gives, relative to that root. Run a package manager from the
  directory holding its lockfile.
- `<default>` is the repo's default branch:
  `git symbolic-ref --short refs/remotes/origin/HEAD` prints `origin/<default>`
  (`origin/master` in persona-web, so never assume `main`).
- `cooldown.sh` is `~/.claude/skills/fix-vuln/cooldown.sh`.
- Shell state doesn't survive between Bash calls: set a variable in the same
  call that uses it.

## 1. Reading the ticket

- Labels: `scsm-auto` and `supply-chain` on every one; `pkgver-<version>`, one
  per locked version; `ghsa-*`, one per GitHub advisory; `debian-cve-*` or
  `ubuntu-cve-*` for distro packages in a base image (section 9).
- Fields, by display name and never by field ID: `Repository` (a list of
  `owner/repo`), `Ecosystem` and `Package` (lists) and `Package Version`. The
  description's Dependency section names the lockfiles.
- One ticket can carry several advisories and several locked versions. Treat
  each locked copy of each package on its own, and give `cooldown.sh` every
  range of every advisory on the ticket for that package.
- `[PRELIMINARY]` in the title: a maintainer published the advisory and GitHub
  hasn't reviewed it. Section 2's check is step 3's check 4, so it runs before
  the 7-day rule.
- `scsm-dev-only`: a dev dependency. Same rules; say so in the PR body, and
  when you ask Ian about the ticket.
- `scsm-deferred`: its meaning is unverified. Never act on it: don't skip or
  wait because of it.
- Ecosystem names differ between tools:

  | Ticket `Ecosystem` | `cooldown.sh` | GitHub advisory `package.ecosystem` |
  |--------------------|---------------|-------------------------------------|
  | npm                | `npm`         | `npm`                               |
  | RubyGems           | `rubygems`    | `rubygems`                          |
  | PyPI               | `pypi`        | `pip`                               |
  | Go, tools          | -             | - (section 10)                      |

## 2. Advisory ranges and severity

Severity and CVE, for step 3's critical and known-exploited checks:

```bash
gh api /advisories/<GHSA> --jq '{severity, cve_id}'
```

The ranges for one package, one per line:

```bash
gh api /advisories/<GHSA> --jq '.vulnerabilities[] | select(.package.ecosystem == "<github-ecosystem>" and .package.name == "<package>") | .vulnerable_version_range'
```

`GHSA-37g9-w4hg-h9qr` (ws) gives four lines: `< 5.2.8`, `>= 6.0.0, < 6.2.7`,
`>= 7.0.0, < 7.5.14` and `>= 8.0.0, < 8.23.0`. Each line is one range. Pass
them to `cooldown.sh` as separate arguments with `xargs -0`, which works the
same in zsh and bash (`mapfile` is bash-only). For several advisories, group
the `gh api` calls:

```bash
{ gh api /advisories/<GHSA-1> --jq '<same filter>'; gh api /advisories/<GHSA-2> --jq '<same filter>'; } \
  | tr '\n' '\0' | xargs -0 ~/.claude/skills/fix-vuln/cooldown.sh <ecosystem> <package> <locked-version>
```

With ws locked at 8.18.0 that printed `pick 8.23.0 2026-11-12`. No output from
the filter means the ecosystem or package name didn't match (PyPI is `pip`
here). Fix the names; `cooldown.sh` with no range exits 2.

**`[PRELIMINARY]` check.** The advisory must be published on the package's
upstream repo, with a range and a patched version for this package.

1. Find the upstream repo in the registry's metadata:

   ```bash
   curl -fsSL https://registry.npmjs.org/<package> | jq -r '.repository.url'      # scoped: @scope%2fname
   curl -fsSL https://rubygems.org/api/v1/gems/<gem>.json | jq -r '.source_code_uri'
   curl -fsSL https://pypi.org/pypi/<package>/json | jq '.info.project_urls'
   ```

   Not on GitHub, or no repo named: the plan path.
2. Read the repo's advisory:

   ```bash
   gh api repos/<owner>/<repo>/security-advisories/<GHSA> --jq '{state, severity, cve_id, patched: [.vulnerabilities[].patched_versions]}'
   ```

   Confirmed means `state` is `published`, and this package has both a range
   and a patched version. A 404 (unpublished, or no such advisory), or any
   missing piece: the plan path.
3. A repo advisory writes all its ranges as one string, commas between ranges
   and spaces inside one (`< 5.2.8, >= 6.0.0 < 6.2.7, ...`). Convert it to
   `cooldown.sh`'s form, one range per line:

   ```bash
   gh api repos/<owner>/<repo>/security-advisories/<GHSA> --jq '.vulnerabilities[] | select(.package.ecosystem == "<github-ecosystem>" and .package.name == "<package>") | .vulnerable_version_range | split(", ")[] | gsub("(?<a>[0-9A-Za-z.+-]) +(?<op>[<>=])"; "\(.a), \(.op)")'
   ```

   On `websockets/ws` this gives the same four ranges as the global advisory.
   Pipe it to `cooldown.sh` as above. Use the repo advisory's severity and CVE
   too, since the global one may not exist yet.

## 3. Known exploited

```bash
curl -fsSL --max-time 30 https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json \
  | jq --arg c <CVE-ID> 'any(.vulnerabilities[]; .cveID == $c)'
```

`true` means known-exploited. `CVE-2021-44228` gave `true`; `CVE-2026-140009`
gave `false`. An advisory with no CVE can't be listed, so treat it as not
known-exploited. If the feed can't be fetched, retry once, then tell Ian and
stop. Never read a failed fetch as `false`.

## 4. The locked version, and "already fixed"

Read lockfiles at `origin/<default>` after a `git fetch origin`, never from the
working tree, which may hold someone's change. Section 7's `lockx.sh` does it
for every format here:

```bash
bash <scratchpad>/lockx.sh locked <lockfile> origin/<default> <package>
```

It prints `name<TAB>version<TAB>source` for each locked copy. npm nests copies
(`node_modules/jsdom/node_modules/ws`), and yarn.lock keeps one entry per range,
so expect several lines.

Each copy is a locked version: run `cooldown.sh` once per copy (step 3). It's
already fixed (step 3) when every copy falls in none of the advisory ranges.
If you're unsure about a comparison, run section 8's audit tool on a clean
checkout of `origin/<default>`.

## 5. Someone else's PR

Search the open PRs once per term: the ticket key, each GHSA ID, each CVE ID,
and the package name.

```bash
gh pr list --repo <owner/repo> --state open --search "<term>" --json number,title,url,author,headRefName
```

A hit counts when the PR changes that package. Check its title, the files it
touches and, for a package-name hit, its diff:

```bash
gh pr diff <number> --repo <owner/repo> --name-only
gh pr diff <number> --repo <owner/repo> | grep -n '<package>'
```

Dependabot, Renovate and other bots count as someone else. Your own
`vln-NNNNN` branch doesn't.

## 6. Making the fix

The spec's order, per ecosystem: update within the existing ranges; else bump
the direct dependency; else a same-major override. `<pick>` is
`cooldown.sh`'s `pick` version, a floor (step 6). `<major>` is its major: `8`
for 8.x, or `0.3` for 0.3.x, since `0.x` minors count as majors. Give every
resolve the tool's date cutoff where it has one.

Scope each override to the vulnerable major. A bare name (`"ws": "^8.23.0"`)
also drags every other major's copy (persona-web locks ws 7 and 8) into that
major, which is a major bump and needs Ian. The scoped forms below were tested
on a tree holding ws 7.5.10 and 8.18.3: each moved only the 8.x copy.

After any fix:

- Run section 7's age check.
- Read the lockfile diff. It should change the target package and what it
  pulls in, nothing else. Undo stray changes.
- Install the way the repo does (`npm ci`, `yarn install`, `bundle install`)
  before running its tests.

### npm (`package-lock.json`)

Cutoff: `--before`. Compute it in the same call:
`before=$(jq -nr 'now - 7*86400 | strftime("%Y-%m-%dT%H:%M:%SZ")')`.

1. `npm update <pkg> --package-lock-only --ignore-scripts --before "$before"`:
   this updates transitive copies too. jsdom's ws went from 8.18.3 to the newest
   release older than the cutoff.
2. `npm install <pkg>@^<pick> --package-lock-only --ignore-scripts --before "$before"`
   for a direct dependency. This writes `^<resolved>` to `package.json`.
3. Add `"overrides": { "<pkg>@^<major>": "^<pick>" }` to `package.json`, then
   `npm install --package-lock-only --ignore-scripts --before "$before"`.

npm 11's only cutoff is `--before`. A lockfile with no `packages` key
(lockfileVersion 1) isn't supported: tell Ian.

### Yarn 2+ (`yarn.lock` with a `__metadata:` block)

Cutoff: `YARN_NPM_MINIMAL_AGE_GATE=10080` (minutes) before each command.
Check that the repo's Yarn reads it:
`YARN_NPM_MINIMAL_AGE_GATE=10080 yarn config get npmMinimalAgeGate` prints
`10080` (Yarn 4.17 and 4.18 do). If not, treat the repo like Yarn 1: no
cutoff.

1. `YARN_NPM_MINIMAL_AGE_GATE=10080 yarn up -R <pkg> --mode=update-lockfile`
2. `YARN_NPM_MINIMAL_AGE_GATE=10080 yarn up <pkg>@^<pick> --mode=update-lockfile`
3. `resolutions` in `package.json`, keyed by each descriptor in the vulnerable
   entry's header line in yarn.lock (`"ws@npm:^8.18.0": "^<pick>"`). Then
   `YARN_NPM_MINIMAL_AGE_GATE=10080 yarn install --mode=update-lockfile`.
   persona-web already scopes its resolutions this way.

### Yarn 1 (`yarn.lock` without `__metadata:`)

No cutoff, and an unconstrained resolve takes the newest release: in one test
it pulled in ws 8.23.2 on the day it was published. So pin by hand, to the
exact `<pick>` or another release at least 7 days old.

- A transitive copy: a `resolutions` entry keyed by the parent's path
  (`"jsdom/ws": "<version>"`; only that copy moves), then
  `yarn install --ignore-scripts`.
- A direct dependency: set the exact version in `package.json`, then
  `yarn install --ignore-scripts`.

### pnpm (`pnpm-lock.yaml`, lockfileVersion 6 or later)

Cutoff: `--config.minimum-release-age=10080` (minutes).

1. `pnpm update <pkg> --lockfile-only --ignore-scripts --config.minimum-release-age=10080`
2. `pnpm add <pkg>@^<pick> --lockfile-only --ignore-scripts --config.minimum-release-age=10080`
3. In `pnpm-workspace.yaml`, under `overrides:`, add `"<pkg>@^<major>": ^<pick>`,
   then
   `pnpm install --lockfile-only --ignore-scripts --config.minimum-release-age=10080`.

pnpm 12 ignores the `pnpm` field in `package.json`, `pnpm.overrides`
included, and only warns about it. A repo on an older pnpm that already keeps
its overrides in `package.json` can add the override there (unverified: check
before use).

### Bundler (`Gemfile.lock`)

The cutoff depends on the Bundler version, which is the `BUNDLED WITH` line at
the end of `Gemfile.lock`. `--cooldown <days>` arrived in 4.0.13 for
`update`/`install`, and on `bundle lock` in 4.0.18. With
`--cooldown 60`, rack resolved to 3.2.7 instead of 3.2.9, and Bundler listed
what it skipped.

1. `bundle lock --update <gem> --conservative --cooldown 7` (4.0.18 and
   later), or `bundle update <gem> --conservative --cooldown 7` (4.0.13 and
   later, which also installs).
2. For a direct gem whose Gemfile requirement blocks the fix, widen that
   requirement to allow `>= <pick>` within its major, then repeat 1.
3. There's no override. If a parent gem's requirement blocks the fix, try
   `bundle lock --update <parent> --conservative --cooldown 7`. If that doesn't
   reach a patched version, take the plan path.

Before 4.0.13 (persona-ci-runners is on 2.4) there's no cutoff. Use
`bundle lock --update <gem> --conservative`, then pin each young gem the age
check finds in the Gemfile, with an exact eligible version and a comment naming
the ticket.

### uv, poetry and pip-tools

None of these is installed on the machine this was written on, so every
command here is **unverified: check before use**.

- **uv** (`uv.lock`). Cutoff: `--exclude-newer <RFC 3339 timestamp>` (the npm
  `$before` value works).
  1. `uv lock --upgrade-package <pkg> --exclude-newer "$before"`
  2. Raise the direct requirement in `pyproject.toml` to
     `<pkg>>=<pick>,<<next major>`, then `uv lock --exclude-newer "$before"`.
  3. `[tool.uv] override-dependencies = ["<pkg>>=<pick>,<<next major>"]`, then
     `uv lock --exclude-newer "$before"`.

  If the cutoff downgrades packages you didn't target, drop it, and hold young
  versions back with `[tool.uv] constraint-dependencies` instead.
- **poetry** (`poetry.lock`). No known cutoff, so pin young versions by hand.
  `poetry update <pkg>`, else `poetry add "<pkg>@^<pick>"`. There's no
  override: a blocking parent means the plan path.
- **pip-tools** (`requirements*.txt` compiled from `.in` files). No known
  cutoff. Run `pip-compile --upgrade-package "<pkg>>=<pick>"` on the `.in` file
  the repo compiles; hold young versions back in its constraints file if it has
  one.

## 7. Lockfile age check

This is step 6's check. Every `name@version` the change adds or changes must be
at least 7 days old. Save this block as `lockx.sh` in your scratchpad with the
Write tool, then run it with `bash`:

```bash
#!/usr/bin/env bash
# lockx.sh: fix-vuln's lockfile reader. Run from the repo root.
#   bash lockx.sh locked <lockfile> <ref> <package>
#       every locked copy of <package> in <lockfile> at <ref>
#   bash lockx.sh added <lockfile> <base-ref> [<new-ref>]
#       each name/version added or changed since <base-ref> (in the working
#       copy, or at <new-ref>), age-checked with cooldown.sh --age.
#       Non-registry sources (git, path, workspace, url) print as "skip".
#       Exit 0: all old enough. 4: something young. 3: something the public
#       registry doesn't list. 1: a registry fetch failed. 2: bad arguments.
set -euo pipefail
export LC_ALL=C
cooldown=${COOLDOWN_SH:-$HOME/.claude/skills/fix-vuln/cooldown.sh}
die() { echo "lockx: $*" >&2; exit 2; }

# Each reads a lockfile on stdin, prints name<TAB>version<TAB>source. Source is
# "registry" for anything from a package index, the public one or a mirror of
# it: those are age-checked by name against the public registry.
lock_npm() { # package-lock.json, lockfileVersion 2 or 3
  jq -r 'if .packages == null then error("no packages key (lockfileVersion 1?)") else . end
    | .packages | to_entries[] | select((.key | contains("node_modules/")) and (.value.link | not))
    | [(.key | sub(".*node_modules/"; "")), .value.version,
       (if (.value.resolved // "" | test("^https?://.*/-/[^/]+\\.tgz$")) then "registry"
        else (.value.resolved // "bundled") end)] | @tsv'
}
lock_yarn_berry() { # yarn.lock with __metadata:
  jq -Rr 'capture("^  resolution: \"(?<n>@?[^@\"]+)@(?<s>[^\"]+)\"$")
    | if (.s | startswith("npm:")) then [.n, .s[4:], "registry"] else [.n, "-", .s] end | @tsv'
}
lock_yarn_v1() { # yarn.lock without __metadata:
  awk '/^[^ #].*:$/ { n = $0; sub(/:$/, "", n); sub(/,.*/, "", n); gsub(/"/, "", n); sub(/@[^@]*$/, "", n); next }
       /^  version / { v = $2; gsub(/"/, "", v) }
       /^  resolved / { r = $2; gsub(/"/, "", r)
         print n "\t" v "\t" ((r ~ /^https?:\/\/.*\/-\/[^\/]+\.tgz(#.*)?$/) ? "registry" : r) }'
}
lock_pnpm() { # pnpm-lock.yaml, lockfileVersion 6 or later: keys of packages:
  awk '/^packages:/ { p = 1; next } /^[^ ]/ { p = 0 }
       p && /^  [^ ].*:$/ { k = $1; sub(/:$/, "", k); gsub(/'\''/, "", k); sub(/^\//, "", k); sub(/\(.*$/, "", k)
         i = match(substr(k, 2), /@/); n = substr(k, 1, i); v = substr(k, i + 2)
         print n "\t" v "\t" ((v ~ /^[0-9][0-9A-Za-z.+-]*$/) ? "registry" : v) }'
}
lock_gemfile() { # Gemfile.lock: GEM specs (any remote) are checked; GIT and PATH specs are not
  awk '/^[A-Z]/ { sec = $1 }
       sec == "GEM" && /^    [^ ]/ { v = $2; gsub(/[()]/, "", v); sub(/-.*/, "", v); print $1 "\t" v "\tregistry" }
       (sec == "GIT" || sec == "PATH") && /^    [^ ]/ { v = $2; gsub(/[()]/, "", v); print $1 "\t" v "\t" tolower(sec) }'
}
lock_toml() { # uv.lock or poetry.lock: [[package]] tables
  awk 'function flush() { if (n != "") print n "\t" v "\t" s; n = v = "" }
       /^\[\[package\]\]/ { flush(); sec = "pkg"; s = "registry"; next }
       /^\[/ { sec = $0 }
       sec == "pkg" && /^name = / { n = $3; gsub(/"/, "", n) }
       sec == "pkg" && /^version = / { v = $3; gsub(/"/, "", v) }
       sec == "pkg" && /^source = / && $0 !~ /^source = \{ registry = / { s = substr($0, 10) }
       sec == "[package.source]" && /^type = / { t = $3; gsub(/"/, "", t); if (t != "legacy") s = t }
       sec == "[package.source]" && /^url = / && s != "registry" { u = $3; gsub(/"/, "", u); s = s " " u }
       END { flush() }'
}

mode=${1:-}
lockfile=${2:-}
base=${3:-}
[[ -n $lockfile && -n $base ]] || die "usage: lockx.sh locked <lockfile> <ref> <package> | added <lockfile> <base-ref> [<new-ref>]"
git rev-parse --verify -q "$base^{commit}" >/dev/null || die "not a commit: $base"
case "$(basename -- "$lockfile")" in
  package-lock.json) x=lock_npm eco=npm ;;
  yarn.lock)
    head=$(git show "$base:./$lockfile" | sed -n '1,20p') || die "cannot read $lockfile at $base"
    if grep -q '^__metadata:' <<<"$head"; then x=lock_yarn_berry; else x=lock_yarn_v1; fi
    eco=npm ;;
  pnpm-lock.yaml) x=lock_pnpm eco=npm ;;
  Gemfile.lock) x=lock_gemfile eco=rubygems ;;
  uv.lock | poetry.lock) x=lock_toml eco=pypi ;;
  *) die "unsupported lockfile: $lockfile" ;;
esac

case $mode in
  locked)
    (($# == 4)) || die "usage: lockx.sh locked <lockfile> <ref> <package>"
    list=$(git show "$base:./$lockfile" | "$x" | sort -u) || die "cannot read $lockfile at $base"
    awk -F'\t' -v p="$4" '$1 == p' <<<"$list"
    ;;
  added)
    (($# == 3 || $# == 4)) || die "usage: lockx.sh added <lockfile> <base-ref> [<new-ref>]"
    old=$(git show "$base:./$lockfile" | "$x" | sort -u) || die "cannot read $lockfile at $base"
    if (($# == 4)); then
      new=$(git show "$4:./$lockfile" | "$x" | sort -u) || die "cannot read $lockfile at $4"
    else
      [[ -f $lockfile ]] || die "no such file: $lockfile"
      new=$("$x" <"$lockfile" | sort -u) || die "cannot parse $lockfile"
    fi
    worst=0
    while IFS=$'\t' read -r name version source; do
      [[ -n $name ]] || continue
      if [[ $source != registry ]]; then
        printf '%s skip %s %s\n' "$name" "$version" "$source"
        continue
      fi
      [[ $eco == pypi ]] && version=${version%%+*} # 2.7.0+cpu: PyPI lists 2.7.0
      rc=0
      out=$("$cooldown" --age "$eco" "$name" "$version" </dev/null) || rc=$?
      case $rc in
        0 | 3 | 4) printf '%s %s\n' "$name" "$out" ;;
        *) printf '%s error %s (cooldown.sh exit %s)\n' "$name" "$version" "$rc" ;;
      esac
      case $rc in
        0) ;;
        4) ((worst == 1)) || worst=4 ;;
        3) ((worst != 0)) || worst=3 ;;
        *) worst=1 ;;
      esac
    done < <(comm -13 <(printf '%s\n' "$old") <(printf '%s\n' "$new"))
    exit "$worst"
    ;;
  *) die "unknown mode: $mode" ;;
esac
```

Run it before every push to the `vln-NNNNN` branch:

```bash
bash <scratchpad>/lockx.sh added <lockfile> origin/<default>
```

Each line starts with the package name. Read every line:

- `<name> ok <version> <published>`: fine.
- `<name> young <version> <published> <eligible>`: hold it back with section
  6's cutoff or a pin. If you can't, step 6 says what happens next.
- `<name> missing <version>` (exit 3): the public registry doesn't list that
  version. It may be private, or a mirror-only build. Ask Ian.
- `<name> skip <version> <source>`: a git, path, workspace or URL source the
  check can't date. List each in the PR body.
- `<name> error <version>`: a registry fetch failed. Retry once, then tell Ian.

What counts as registry: npm tarball URLs (`.../-/<name>-<version>.tgz`, on
any host); Yarn 2+ `npm:` resolutions; GEM sections of `Gemfile.lock`,
whatever their remote; uv's `source = { registry = ... }`; and poetry entries
with no `[package.source]` or a `legacy` one. Persona's repos resolve public
gems and PyPI packages through an internal mirror, so checking for the public
host would skip every gem. A private package under a name nobody has taken on
the public registry comes back `missing`.

Each extractor was checked against real history: the last two revisions of
persona-web's `yarn.lock` (`ws 8.21.3`) and `Gemfile.lock` (`httpx 1.9.2`),
persona-scanner's `uv.lock` (`ddtrace 4.8.2`), and generated `pnpm-lock.yaml`
(v9) and Yarn 1 lockfiles before and after a ws bump. poetry was checked
against Poetry's own lockfile and its url, git, directory and legacy-source
test fixtures.

## 8. Audit tools

Use whichever the repo uses (look in its CI config, `Makefile` and
`package.json` scripts); if it uses none, the one for its package manager:

| Lockfile | Command |
|----------|---------|
| `package-lock.json` | `npm audit --package-lock-only` |
| Yarn 2+ `yarn.lock` | `yarn npm audit -A -R` |
| Yarn 1 `yarn.lock` | `yarn audit` |
| `pnpm-lock.yaml` | `pnpm audit` |
| `Gemfile.lock` | `bundle-audit check --update` |
| uv, poetry, pip-tools | `pip-audit` (unverified: check before use) |

If the advisory, by GHSA or CVE ID or by package and version, is still flagged
after the fix, stop and tell Ian (step 6). If the tool can't run (some can't
reach an advisory database through a mirror), say so in the PR body and name
the check you did instead: section 4's `locked` output against the ranges.

## 9. Base images (`debian-cve-*`, `ubuntu-cve-*`)

These cite an image inventory in `persona-id/persona-docker-images`, for
example `infra-tools/debian-minimal.inventory.json`. Read that repo's
`AGENTS.md` before changing anything. It requires `make`, and committing
`.buildkite/data.json` alongside any Dockerfile change, or CI fails.

Distro packages are exempt from the 7-day rule, and so are base-image digest
bumps that carry them: skip `cooldown.sh` and section 7 for them.

1. **Find the image.** In the inventory, `.config.dockerfile` is the
   Dockerfile, and `.platforms[].os` is the distro and version:

   ```bash
   jq -r '.config.dockerfile, (.platforms | to_entries[] | "\(.key) \(.value.os.id) \(.value.os.version)")' <inventory>
   jq -r --arg p <package> '.platforms | to_entries[] | .key as $plat | .value.packages[]
     | select(.name == $p or .source == $p) | [$plat, .name, .version, .source, .source_version] | @tsv' <inventory>
   ```

   The trackers work by source package, the `source` column (`openssl` for
   `libssl3t64`). Map the version to a codename: Debian 12 bookworm, 13
   trixie; Ubuntu 22.04 jammy, 24.04 noble.
2. **Is a fix out?**
   - Debian: `https://security-tracker.debian.org/tracker/<CVE-ID>`. Read the
     source package's row for the codename (`fixed` with a version, or
     `vulnerable`):
     `curl -fsSL https://security-tracker.debian.org/tracker/<CVE-ID> | sed -e 's/<[^>]*>/ /g' | grep -E '<codename>'`
   - Ubuntu: `https://ubuntu.com/security/<CVE-ID>`, or as JSON:
     `curl -fsSL https://ubuntu.com/security/cves/<CVE-ID>.json | jq '.packages[] | {name, statuses: [.statuses[] | select(.release_codename == "<codename>")]}'`.
     `released` carries the fixed version in `description`; `needed`,
     `deferred` and `pending` mean no fix yet.

   Nothing fixed for the image's release means Blocked, with the tracker URL
   and no `Eligible:` line, since nobody knows when a fix will land (step 3).
3. **Pin bump or rebuild.**
   - The Dockerfile pins the package (`<package>=<version>`): bump the pin to
     the fixed version.
   - The Dockerfile is listed in `.buildkite/digest-pinned-dockerfiles.json`
     and the package comes from its base image: `bin/pin-digests update
     <Dockerfile>`, then `make`. It needs registry access (unverified: check
     before use).
   - Otherwise it's a rebuild. Follow the repo's "Forcing a Rebuild Without
     Dockerfile Changes" (an `# Updated <date>` comment above `FROM`), run
     `make`, and commit the Dockerfile and `data.json`. That only helps if the
     build fetches the package fresh: an `apt-get install` or
     `apt-get upgrade` in the Dockerfile, or a base tag that already carries
     the fix.
   - If none of these would change the package, or the image isn't built in
     `persona-docker-images`, a rebuild has nothing to commit: take the plan
     path.
4. **Confirm the version.** CI regenerates the image's inventory on the PR;
   inventories aren't generated on a laptop. When the new inventory lands (an
   automatic commit, or `bin/inventory fetch` as that repo's `AGENTS.md`
   describes), rerun step 1's package query on it. Every platform must show at
   least the tracker's fixed version.

## 10. Go and `tools`

The plan path, for now. `cooldown.sh` doesn't know these ecosystems (exit 2),
so don't run it.
