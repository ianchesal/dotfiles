#!/usr/bin/env bash
#
# fix-vuln's lockfile reader. Run it from the repo root.
#
# Usage: lockx.sh locked <lockfile> <ref> <package>
#
#   Every locked copy of <package> in <lockfile> at <ref>, one per line:
#   name<TAB>version<TAB>source. PyPI names match in any PEP 503 spelling, and
#   an aliased npm entry counts as the package it installs. Exit 3 when no copy
#   matches, which never means "already fixed".
#
#        lockx.sh added <lockfile> <base-ref> [<new-ref>]
#
#   Each name/version added or changed since <base-ref> (in the working copy,
#   or at <new-ref>), age-checked with cooldown.sh --age. Non-registry sources
#   (git, path, workspace, url) print as "skip". Exit 0: all old enough. 4:
#   something young. 3: something the public registry doesn't list. 1: a
#   registry fetch failed.
#
# Both modes exit 2 on bad arguments or a lockfile format they don't read
# (package-lock.json before lockfileVersion 2, pnpm-lock.yaml before 6).
#
# Env: COOLDOWN_SH the cooldown.sh to call (default: the one beside this
# skill's deployed copy; tests point it at a fake).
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
    | [(.value.name // (.key | sub(".*node_modules/"; ""))), .value.version,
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
  awk '/^lockfileVersion:/ { v = $2; gsub(/'\''/, "", v)
         if (v + 0 < 6) { print "lockx: pnpm lockfileVersion " v " is not supported (6 or later)" > "/dev/stderr"; bad = 1; exit 2 } }
       END { if (bad) exit 2 }
       /^packages:/ { p = 1; next } /^[^ ]/ { p = 0 }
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
    pypi=
    [[ $eco == pypi ]] && pypi=1
    found=$(awk -F'\t' -v p="$4" -v pypi="$pypi" '
      function norm(s) { if (pypi) { s = tolower(s); gsub(/[-_.]+/, "-", s) } return s }
      norm($1) == norm(p)' <<<"$list")
    if [[ -z $found ]]; then
      echo "lockx: no copy of $4 in $lockfile at $base" >&2
      exit 3
    fi
    printf '%s\n' "$found"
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
