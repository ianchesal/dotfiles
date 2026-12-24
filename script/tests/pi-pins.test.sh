#!/usr/bin/env bash
#
# Tests for script/pi-pins, run against a fake gh and scratch pin files -- no
# network, and the repo's own pi/ files are never rewritten.
#
# Run: script/tests/pi-pins.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pp=$here/../pi-pins

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0
check() {
  local label=$1 expected=$2 actual=$3
  if [ "$expected" = "$actual" ]; then
    printf '  ok   %s\n' "$label"
  else
    printf '  FAIL %s\n       expected: %s\n       actual:   %s\n' "$label" "$expected" "$actual"
    failures=$((failures + 1))
  fi
}

# "Now" is 2026-12-24T00:00:00Z; the 7-day cutoff is 2026-12-17T00:00:00Z.
export PI_PINS_NOW=1798070400
export PI_PINS_DIR=$work/pi
export GH_BIN=$work/gh
mkdir -p "$PI_PINS_DIR"

# The fake answers `gh api --paginate repos/<o>/<r>/releases?... --jq <filter>`
# by running the real jq filter over a canned releases file.
mkdir -p "$work/releases"
cat >"$GH_BIN" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
path= filter=
while [ $# -gt 0 ]; do
  case "$1" in
    api | --paginate) shift ;;
    --jq) filter=$2; shift 2 ;;
    *) path=$1; shift ;;
  esac
done
repo=${path#repos/}
repo=${repo%%/releases*}
jq -r "$filter" "$(dirname "$0")/releases/${repo//\//_}.json"
SH
chmod +x "$GH_BIN"

rel() { printf '{"tag_name":"%s","published_at":"%s","draft":%s,"prerelease":%s}' "$1" "$2" "${3:-false}" "${4:-false}"; }

# acme/tool: v1.2.0 is old enough; v1.3.0 is too new; v1.10.0 is a draft;
# v1.4.0 is a prerelease. Version order must be numeric (1.10 > 1.3).
printf '[%s,%s,%s,%s,%s]' \
  "$(rel v1.3.0 2026-12-20T00:00:00Z)" "$(rel v1.10.0 2026-12-01T00:00:00Z true)" \
  "$(rel v1.4.0 2026-12-01T00:00:00Z false true)" "$(rel v1.2.0 2026-12-10T00:00:00Z)" \
  "$(rel v1.1.0 2026-11-01T00:00:00Z)" >"$work/releases/acme_tool.json"
# acme/fresh: nothing newer than the pin.
printf '[%s]' "$(rel v2.0.0 2026-11-01T00:00:00Z)" >"$work/releases/acme_fresh.json"
# acme/multi: two tag families from one repo; cli-v9 must never be picked for skill-v*.
printf '[%s,%s,%s]' \
  "$(rel cli-v9.0.0 2026-11-01T00:00:00Z)" "$(rel skill-v4.2.0 2026-12-16T00:00:00Z)" \
  "$(rel skill-v4.1.0 2026-11-01T00:00:00Z)" >"$work/releases/acme_multi.json"
# acme/older: the pin is newer than every release old enough -- never move back.
printf '[%s,%s]' "$(rel v3.1.0 2026-12-22T00:00:00Z)" "$(rel v3.0.0 2026-11-01T00:00:00Z)" \
  >"$work/releases/acme_older.json"

cat >"$PI_PINS_DIR/settings.json" <<'JSON'
{
  "defaultProvider": "openrouter",
  "packages": [
    "git:github.com/acme/tool@v1.1.0",
    { "source": "git:github.com/acme/fresh@v2.0.0", "skills": ["skills/*"] },
    "git:github.com/acme/older@v3.1.0",
    "npm:@acme/not-git@1.0.0"
  ]
}
JSON
printf '# comment\nmulti https://github.com/acme/multi skill-v4.1.0 .pi\n' >"$PI_PINS_DIR/vendor"

echo 'pi-pins outdated'
out=$("$pp" outdated)
line() { grep -E "^$1 " <<<"$out" | awk '{print $2, $3}'; }
check 'candidate is the newest release past the delay' 'v1.1.0 v1.2.0' "$(line acme/tool)"
check 'no candidate when nothing is newer' 'v2.0.0 (none)' "$(line acme/fresh)"
check 'a pin newer than every eligible release has no candidate' 'v3.1.0 (none)' "$(line acme/older)"
check 'vendor pins stay inside their tag family' 'skill-v4.1.0 skill-v4.2.0' "$(line multi)"
check 'newest is reported even when too new' 'v1.3.0 (4d old)' "$(grep -E '^acme/tool ' <<<"$out" | awk '{print $4, $5, $6}')"
check 'npm packages are not git pins' no "$(grep -q not-git <<<"$out" && echo yes || echo no)"

echo 'pi-pins bump'
cp "$PI_PINS_DIR/settings.json" "$work/settings.before"
"$pp" bump multi >/dev/null
check 'a named bump moves only that pin' 'multi https://github.com/acme/multi skill-v4.2.0 .pi' "$(grep '^multi' "$PI_PINS_DIR/vendor")"
check 'and leaves settings.json alone' same "$(cmp -s "$work/settings.before" "$PI_PINS_DIR/settings.json" && echo same || echo changed)"
check 'vendor comments survive' '# comment' "$(head -1 "$PI_PINS_DIR/vendor")"

out=$("$pp" bump)
check 'bump all reports what moved' 'bumped  acme/tool v1.1.0 -> v1.2.0' "$out"
check 'string package source is rewritten' 'git:github.com/acme/tool@v1.2.0' "$(jq -r '.packages[0]' "$PI_PINS_DIR/settings.json")"
check 'object package without a candidate is untouched' 'git:github.com/acme/fresh@v2.0.0 skills/*' \
  "$(jq -r '.packages[1] | .source + " " + .skills[0]' "$PI_PINS_DIR/settings.json")"
check 'other settings survive' openrouter "$(jq -r .defaultProvider "$PI_PINS_DIR/settings.json")"

check 'a second bump has nothing to do' 'nothing to bump' "$("$pp" bump)"

# Object-form source with a candidate.
jq '.packages[1].source = "git:github.com/acme/tool@v1.1.0"' "$PI_PINS_DIR/settings.json" >"$work/s" && mv "$work/s" "$PI_PINS_DIR/settings.json"
"$pp" bump acme/tool >/dev/null
check 'object package source is rewritten, its filter kept' 'git:github.com/acme/tool@v1.2.0 skills/*' \
  "$(jq -r '.packages[1] | .source + " " + .skills[0]' "$PI_PINS_DIR/settings.json")"

if [ "$failures" -ne 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
echo 'all pi-pins tests passed'
