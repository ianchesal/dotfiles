#!/usr/bin/env bash
#
# Tests for home/dot_claude/skills/fix-vuln/executable_cooldown.sh. Drives it
# against a fake curl that serves fixture registry responses from a scratch
# dir, with NOW pinned, so nothing talks to a real registry.
#
# Run: script/tests/fix-vuln-cooldown.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject=$here/../../home/dot_claude/skills/fix-vuln/executable_cooldown.sh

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

# A fake curl. It records each URL it is asked for (its last argument) in
# $FIX/urls and answers with the fixture stored under that URL's key, or fails
# the way `curl -f` does on a 404.
fix=$work/fix
mkdir -p "$fix" "$work/bin"
: >"$fix/urls"
key() { printf '%s' "$1" | sed -E 's#^https://##; s#[^A-Za-z0-9._-]#_#g'; }
serve() { cat >"$fix/$(key "$1")"; } # serve <url> < body
cat >"$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
url=${*: -1}
echo "$url" >>"$FIX/urls"
f=$FIX/$(printf '%s' "$url" | sed -E 's#^https://##; s#[^A-Za-z0-9._-]#_#g')
[ -e "$f" ] || { echo 'curl: (22) The requested URL returned error: 404' >&2; exit 22; }
cat "$f"
FAKE
chmod +x "$work/bin/curl"

now=1796774400 # 2026-12-09T00:00:00Z

# expect <want-exit> <want-stdout> <cooldown args...>
# Env vars set before `expect` (COOLDOWN_DAYS, NOW) reach the script.
expect() {
  local want_code=$1 want_out=$2 out code
  shift 2
  if out=$(CURL_BIN=$work/bin/curl FIX=$fix NOW=${NOW:-$now} "$subject" "$@" 2>"$work/err"); then code=0; else code=$?; fi
  check "${*:-<no args>}" "$want_out|$want_code" "$out|$code"
}

# --- npm fixtures ------------------------------------------------------------
# 8.23.2 is unpublished (in time, not in versions), 8.23.3 is deprecated and
# 8.24.0-beta.1 is a prerelease: none of them may count as a fix.
serve https://registry.npmjs.org/demo <<'JSON'
{"name":"demo",
 "time":{"created":"2025-01-01T00:00:00.000Z","modified":"2026-12-05T00:00:00.000Z",
   "7.5.9":"2026-01-01T00:00:00.000Z","7.5.10":"2026-11-20T00:00:00.000Z","8.17.1":"2026-06-01T00:00:00.000Z",
   "8.23.0":"2026-11-01T00:00:00.000Z","8.23.1":"2026-12-05T00:00:00.000Z","8.23.2":"2026-11-15T00:00:00.000Z",
   "8.23.3":"2026-11-28T00:00:00.000Z","8.24.0-beta.1":"2026-11-25T00:00:00.000Z","9.0.0":"2026-10-01T00:00:00.000Z"},
 "versions":{"7.5.9":{},"7.5.10":{},"8.17.1":{},"8.23.0":{},"8.23.1":{},
   "8.23.3":{"deprecated":"broken build"},"8.24.0-beta.1":{},"9.0.0":{}}}
JSON

zero='{"name":"zero","time":{"0.3.1":"2026-01-01T00:00:00.000Z","0.3.2":"2026-10-01T00:00:00.000Z","0.4.0":"2026-10-01T00:00:00.000Z"},
 "versions":{"0.3.1":{},"0.3.2":{},"0.4.0":{}}}'
printf '%s' "$zero" | serve https://registry.npmjs.org/zero
printf '%s' "$zero" | serve https://registry.npmjs.org/@acme%2fwidget

jq -n '[range(0;1500) | "1.\(.).0"] as $v
  | {name:"big", time:($v|map({key:.,value:"2026-01-01T00:00:00.000Z"})|from_entries),
     versions:($v|map({key:.,value:{}})|from_entries)}' | serve https://registry.npmjs.org/big
printf '<html>rate limited</html>' | serve https://registry.npmjs.org/garbage

echo "fix-vuln-cooldown"

# --- pick mode, npm ------------------------------------------------------------
R7='>= 7.0.0, < 7.5.10'
R8='>= 8.0.0, < 8.23.1'
expect 0 'pick 7.5.10 2026-11-20' npm demo 7.5.9 "$R8" "$R7"
expect 4 $'young 8.23.1 2026-12-05 2026-12-12\nother 9.0.0 2026-10-01' npm demo 8.17.1 "$R8" "$R7"
COOLDOWN_DAYS=3 expect 0 'pick 8.23.1 2026-12-05' npm demo 8.17.1 "$R8" "$R7"
# A gap between two vulnerable ranges in one major is patched.
expect 0 'pick 8.17.1 2026-06-01' npm demo 8.10.0 '>= 8.0.0, < 8.17.1' '>= 8.20.0, < 8.23.1'
expect 5 'other 8.17.1 2026-06-01' npm demo 7.5.9 '>= 7.0.0, < 8.0.0'
expect 5 '' npm demo 7.5.9 '>= 7.0.0, < 8.0.0' '>= 8.0.0, < 8.23.1' '>= 9.0.0'
expect 3 'none' npm demo 7.5.9 '>= 7.0.0'
expect 3 'none' npm demo 7.5.9 '= 7.5.10' '>= 8.0.0'
# Values copied from Jira can carry spaces and a leading v.
expect 0 'pick 7.5.10 2026-11-20' npm demo ' v7.5.9 ' ' >=7.0.0 ,<7.5.10 '
expect 0 'pick 7.5.10 2026-11-20' NPM demo 7.5.9 "$R7"
# For 0.x, the major is the 0.y pair.
expect 0 'pick 0.3.2 2026-10-01' npm zero 0.3.1 '< 0.3.2'
expect 5 'other 0.4.0 2026-10-01' npm zero 0.3.1 '>= 0.3.0, < 0.4.0'
expect 0 'pick 0.3.2 2026-10-01' npm @acme/widget 0.3.1 '< 0.3.2'
check "scoped name fetched with %2f" 1 "$(grep -cx 'https://registry.npmjs.org/@acme%2fwidget' "$fix/urls" || true)"
# Thousands of releases still answer correctly (and quickly: no process per release).
expect 0 'pick 1.1400.0 2026-01-01' npm big 1.0.0 '< 1.1400.0'

# --- fetch failures ------------------------------------------------------------
expect 1 '' npm missing-pkg 1.0.0 '< 2.0.0'
check "fetch failure names the URL" 1 "$(grep -c 'https://registry.npmjs.org/missing-pkg' "$work/err" || true)"
# A 200 that isn't JSON is a failed fetch, never jq's own exit code.
expect 1 '' npm garbage 1.0.0 '< 2.0.0'

# --- usage errors, caught before any fetch --------------------------------------
: >"$fix/urls"
expect 2 ''
expect 2 '' go golang.org/x/net 0.1.0 '< 0.2.0'
expect 2 '' npm demo 7.5.9
expect 2 '' npm demo 7.5.9 '~> 7.5'
expect 2 '' npm demo 7.5.9 '>= 7.0.0,'
expect 2 '' npm demo not-a-version '< 1'
check "usage errors fetch nothing" 0 "$(wc -l <"$fix/urls" | tr -d ' ')"

if [ "$failures" -gt 0 ]; then
  printf '  %d failure(s)\n' "$failures"
  exit 1
fi
