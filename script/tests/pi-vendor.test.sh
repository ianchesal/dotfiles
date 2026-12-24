#!/usr/bin/env bash
#
# Tests for script/pi-vendor, run against a local upstream repo and a scratch
# agent dir -- nothing is fetched from the network and ~/.pi is never touched.
#
# Run: script/tests/pi-vendor.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pv=$here/../pi-vendor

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

g() { git -c core.excludesFile=/dev/null -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }

# Upstream: .pi/ holds what we want, big/ stands in for the 1.2 GB we don't.
up=$work/upstream
g init -q "$up"
g -C "$up" config uploadpack.allowFilter true
mkdir -p "$up/.pi/skills/thing" "$up/big"
echo one >"$up/.pi/skills/thing/SKILL.md"
echo blob >"$up/big/huge"
g -C "$up" add -A
g -C "$up" commit -qm one
g -C "$up" tag skill-v1.0.0
g -C "$up" tag cli-v1.0.0 # a second tag on the same commit
echo two >"$up/.pi/skills/thing/SKILL.md"
g -C "$up" commit -qam two
g -C "$up" tag skill-v1.1.0
url=file://$up

export PI_CODING_AGENT_DIR=$work/agent
export PI_VENDOR_LIST=$work/vendor
dir=$PI_CODING_AGENT_DIR/vendor/thing

printf '# comment\n\nthing %s skill-v1.0.0 .pi\n' "$url" >"$PI_VENDOR_LIST"

if "$pv" --check >/dev/null; then status=0; else status=$?; fi
check '--check reports a missing checkout as drift' 1 "$status"
check '--check creates nothing' no "$([ -e "$dir" ] && echo yes || echo no)"

out=$("$pv")
check 'a missing entry is cloned' 'added   thing skill-v1.0.0' "$out"
check 'the pinned tag is checked out' one "$(cat "$dir/.pi/skills/thing/SKILL.md")"
check 'only the sparse path is on disk' no "$([ -e "$dir/big" ] && echo yes || echo no)"
check 'the clone is shallow' true "$(git -C "$dir" rev-parse --is-shallow-repository)"

out=$("$pv")
check 'a checkout on its tag is left alone, even when the commit has two tags' 'ok      thing skill-v1.0.0' "$out"
if "$pv" --check >/dev/null; then status=0; else status=$?; fi
check '--check passes when everything is pinned' 0 "$status"

printf 'thing %s skill-v1.1.0 .pi\n' "$url" >"$PI_VENDOR_LIST"
if "$pv" --check >/dev/null; then status=0; else status=$?; fi
check '--check reports a moved pin as drift' 1 "$status"
check '--check leaves the old tag checked out' one "$(cat "$dir/.pi/skills/thing/SKILL.md")"
"$pv" >/dev/null
check 'a new pin moves the checkout' two "$(cat "$dir/.pi/skills/thing/SKILL.md")"
check 'and keeps it sparse' no "$([ -e "$dir/big" ] && echo yes || echo no)"

mkdir -p "$PI_CODING_AGENT_DIR/vendor/old"
out=$("$pv")
check 'an unlisted checkout is reported as stale' yes "$(grep -q '^stale   old' <<<"$out" && echo yes || echo no)"
check 'and is not deleted' yes "$([ -d "$PI_CODING_AGENT_DIR/vendor/old" ] && echo yes || echo no)"

printf 'thing https://example.invalid/other skill-v1.1.0 .pi\n' >"$PI_VENDOR_LIST"
if "$pv" >/dev/null 2>&1; then status=0; else status=$?; fi
check 'a checkout of some other repo is refused' 1 "$status"
check 'and left in place' two "$(cat "$dir/.pi/skills/thing/SKILL.md")"

printf 'thing %s\n' "$url" >"$PI_VENDOR_LIST"
if "$pv" >/dev/null 2>&1; then status=0; else status=$?; fi
check 'a malformed line is an error' 1 "$status"

if [ "$failures" -ne 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
echo 'all pi-vendor tests passed'
