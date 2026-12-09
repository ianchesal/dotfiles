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
# $FIX/urls and answers with the fixture stored under that URL's key, writing
# the body to -o's file (or stdout) and the status to stdout when -w is given.
# A URL with a status fixture fails the way `curl -f` does on that HTTP status;
# a URL with no fixture at all fails the way an unreachable host does.
fix=$work/fix
mkdir -p "$fix" "$work/bin"
: >"$fix/urls"
key() { printf '%s' "$1" | sed -E 's#^https://##; s#[^A-Za-z0-9._-]#_#g'; }
serve() { cat >"$fix/$(key "$1")"; }                   # serve <url> < body
http_error() { printf '%s' "$2" >"$fix/$(key "$1").status"; } # http_error <url> <status>
cat >"$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
out= wfmt=
while [ "$#" -gt 1 ]; do
  case $1 in
    -o) out=$2; shift ;;
    -w) wfmt=$2; shift ;;
  esac
  shift
done
url=$1
echo "$url" >>"$FIX/urls"
f=$FIX/$(printf '%s' "$url" | sed -E 's#^https://##; s#[^A-Za-z0-9._-]#_#g')
if [ -e "$f.status" ]; then
  status=$(cat "$f.status")
  [ -z "$wfmt" ] || printf '%s' "$status"
  echo "curl: (22) The requested URL returned error: $status" >&2
  exit 22
fi
if [ ! -e "$f" ]; then
  [ -z "$wfmt" ] || printf '000'
  echo 'curl: (6) Could not resolve host' >&2
  exit 6
fi
if [ -n "$out" ]; then cat "$f" >"$out"; else cat "$f"; fi
[ -z "$wfmt" ] || printf '200'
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
# A 200 with nothing in it, as a misbehaving proxy or mirror might send.
printf '' | serve https://registry.npmjs.org/empty
printf '  \n' | serve https://registry.npmjs.org/blank
printf '[]' | serve https://rubygems.org/api/v1/versions/nothing.json
# A private package: the public registry has never heard of it.
http_error https://registry.npmjs.org/@acme%2fprivate 404

# --- RubyGems and PyPI fixtures ----------------------------------------------
# RubyGems lists one entry per platform: 3.1.9's java build came out first.
serve https://rubygems.org/api/v1/versions/demo-gem.json <<'JSON'
[{"number":"3.1.8","platform":"ruby","prerelease":false,"created_at":"2026-10-01T00:00:00.000Z"},
 {"number":"3.1.9","platform":"ruby","prerelease":false,"created_at":"2026-11-25T10:00:00.000Z"},
 {"number":"3.1.9","platform":"java","prerelease":false,"created_at":"2026-11-24T09:30:00.123Z"},
 {"number":"3.2.0.rc1","platform":"ruby","prerelease":true,"created_at":"2026-10-15T00:00:00.000Z"},
 {"number":"4.0.0","platform":"ruby","prerelease":false,"created_at":"2026-09-01T00:00:00.000Z"}]
JSON

# 1.4.2 has no files, 1.4.3 is yanked and 1.5.0rc1 is a prerelease.
demo_py='{"info":{"name":"demo-py"},"releases":{
 "1.4.0":[{"upload_time_iso_8601":"2026-05-01T00:00:00.123456Z","yanked":false}],
 "1.4.1":[{"upload_time_iso_8601":"2026-11-30T12:00:00.000000Z","yanked":false},
          {"upload_time_iso_8601":"2026-11-30T11:00:00.000000Z","yanked":false}],
 "1.4.2":[],
 "1.4.3":[{"upload_time_iso_8601":"2026-11-01T00:00:00.000000Z","yanked":true}],
 "1.5.0rc1":[{"upload_time_iso_8601":"2026-10-01T00:00:00.000000Z","yanked":false}]}}'
printf '%s' "$demo_py" | serve https://pypi.org/pypi/demo-py/json
printf '%s' "$demo_py" | serve https://pypi.org/pypi/foo-bar-baz/json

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
expect 3 'none' npm demo 7.5.9 '= 7.5.9' '= 7.5.10' '>= 8.0.0'
# A current version in none of the ranges needs nothing, whatever is above it.
expect 0 'clean 7.5.10' npm demo 7.5.10 "$R8" "$R7"
expect 0 'clean 7.5.10' npm demo 7.5.10 '>= 8.0.0, < 8.23.0'
expect 0 'clean 9.0.0' npm demo 9.0.0 '>= 8.0.0, < 8.23.0'
# One argument can hold several ranges, one per line, as a $(gh api ...)
# capture of several advisories does. Blank lines are skipped, but an argument
# with no range at all (a gh call that printed nothing) is a usage error, and
# the exit code is cooldown.sh's own, never a wrapper's.
expect 0 'pick 7.5.10 2026-11-20' npm demo 7.5.9 "$R8"$'\n'"$R7"
expect 4 $'young 8.23.1 2026-12-05 2026-12-12\nother 9.0.0 2026-10-01' npm demo 8.17.1 $'\n'"$R8"$'\n\n'"$R7"$'\n'
expect 5 'other 8.17.1 2026-06-01' npm demo 7.5.9 "$(printf '%s\n' '>= 7.0.0, < 8.0.0')"
expect 2 '' npm demo 7.5.9 ''
expect 2 '' npm demo 7.5.9 "$R7" $'\n  \n'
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

# --- pick mode, RubyGems and PyPI ------------------------------------------------
# The earliest platform's date counts.
expect 0 'pick 3.1.9 2026-11-24' rubygems demo-gem 3.1.8 '< 3.1.9'
expect 5 'other 4.0.0 2026-09-01' RubyGems demo-gem 3.1.8 '>= 3.0.0, < 3.2.0'
# The earliest file's date counts.
expect 0 'pick 1.4.1 2026-11-30' pypi demo-py 1.4.0 '< 1.4.1'
expect 3 'none' PyPI demo-py 1.4.0 '< 1.4.2'
# PyPI names are fetched under their PEP 503 normalized form.
expect 0 'pick 1.4.1 2026-11-30' pypi Foo_Bar.baz 1.4.0 '< 1.4.1'
check "PyPI name normalized" 1 "$(grep -cx 'https://pypi.org/pypi/foo-bar-baz/json' "$fix/urls" || true)"

# --- --age: one exact release, stable or not ---------------------------------------
expect 0 'ok 7.5.10 2026-11-20' --age npm demo 7.5.10
expect 4 'young 8.23.1 2026-12-05 2026-12-12' --age npm demo 8.23.1
COOLDOWN_DAYS=3 expect 0 'ok 8.23.1 2026-12-05' --age npm demo 8.23.1
expect 0 'ok 8.24.0-beta.1 2026-11-25' --age npm demo 8.24.0-beta.1
expect 3 'missing 8.23.2' --age npm demo 8.23.2
expect 3 'missing 1.0.0' --age npm demo 1.0.0
expect 0 'ok 3.1.9 2026-11-24' --age rubygems demo-gem 3.1.9
expect 3 'missing 1.4.2' --age pypi demo-py 1.4.2
expect 1 '' --age npm missing-pkg 1.0.0
# A 404 means the public registry doesn't list the package: a private one.
expect 3 'missing 1.0.0' --age npm @acme/private 1.0.0

# --- fetch failures ------------------------------------------------------------
expect 1 '' npm missing-pkg 1.0.0 '< 2.0.0'
check "fetch failure names the URL" 1 "$(grep -c 'https://registry.npmjs.org/missing-pkg' "$work/err" || true)"
# A 200 that isn't JSON is a failed fetch, never jq's own exit code.
expect 1 '' npm garbage 1.0.0 '< 2.0.0'
# So is a 200 with no releases in it, never "no patched release".
expect 1 '' npm empty 1.0.0 '< 2.0.0'
expect 1 '' npm blank 1.0.0 '< 2.0.0'
expect 1 '' --age npm empty 1.0.0
expect 1 '' rubygems nothing 1.0.0 '< 2.0.0'
# Outside --age, a 404 is a failed fetch: the ticket named a public package.
expect 1 '' npm @acme/private 1.0.0 '< 2.0.0'

# --- usage errors, caught before any fetch --------------------------------------
: >"$fix/urls"
expect 2 ''
expect 2 '' go golang.org/x/net 0.1.0 '< 0.2.0'
expect 2 '' npm demo 7.5.9
expect 2 '' npm demo 7.5.9 '~> 7.5'
expect 2 '' npm demo 7.5.9 '>= 7.0.0,'
expect 2 '' npm demo not-a-version '< 1'
expect 2 '' --age npm demo
expect 2 '' --age go x 1.0.0
expect 2 '' --age npm demo 7.5.10 extra
check "usage errors fetch nothing" 0 "$(wc -l <"$fix/urls" | tr -d ' ')"

if [ "$failures" -gt 0 ]; then
  printf '  %d failure(s)\n' "$failures"
  exit 1
fi
