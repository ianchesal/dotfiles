#!/usr/bin/env bash
#
# Tests for script/pi-config, run against scratch files only -- the real
# ~/.pi/agent is never read or written.
#
# Run: script/tests/pi-config.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$here/../..
pc=$repo/script/pi-config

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

cat >"$work/managed-settings.json" <<'JSON'
{ "defaultProvider": "openrouter", "enabledModels": ["a", "b"] }
JSON

echo 'pi-config settings'

out=$("$pc" settings "$work/managed-settings.json" </dev/null)
check 'empty stdin (no live file) yields the managed keys' \
  '{"defaultProvider":"openrouter","enabledModels":["a","b"]}' "$(jq -cS . <<<"$out")"

out=$(printf '{"packages":["x"],"defaultProvider":"anthropic","enabledModels":["z"]}' |
  "$pc" settings "$work/managed-settings.json")
check 'managed keys replace the live ones' 'openrouter a,b' \
  "$(jq -r '.defaultProvider + " " + (.enabledModels | join(","))' <<<"$out")"
check 'keys pi wrote itself survive' '["x"]' "$(jq -c .packages <<<"$out")"

# Already merged, but formatted the way nobody would: echoed byte for byte so
# chezmoi diff stays quiet.
printf '{"enabledModels":["a","b"],\n   "defaultProvider":"openrouter", "packages":[]}' >"$work/odd.json"
"$pc" settings "$work/managed-settings.json" <"$work/odd.json" >"$work/odd.out"
if cmp -s "$work/odd.json" "$work/odd.out"; then check 'unchanged input is echoed verbatim' same same; else
  check 'unchanged input is echoed verbatim' same different
fi

if printf 'not json' | "$pc" settings "$work/managed-settings.json" >/dev/null 2>&1; then status=0; else status=$?; fi
check 'malformed live settings.json is an error, not a clobber' 1 "$status"

if printf '{}' | "$pc" settings "$work/missing.json" >/dev/null 2>&1; then status=0; else status=$?; fi
check 'a missing managed file is an error' 1 "$status"

echo 'repo config'
check 'pi/settings.json is a JSON object' true "$(jq 'type == "object"' "$repo/pi/settings.json")"
check 'pi allows roughly ten minutes of exponential backoff' 14 "$(jq '.retry.maxRetries // 0' "$repo/pi/settings.json")"

if [ "$failures" -ne 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
echo 'all pi-config tests passed'
