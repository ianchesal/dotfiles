#!/usr/bin/env bash
#
# Tests for home/dot_claude/skills/vln-dispatch/executable_pool.sh. Drives the
# pool against a fake herdr, a fake gh and a fake add-worktree.sh, with real
# throwaway git repos as checkouts, so no real worktree, workspace, claude or
# GitHub call is made.
#
# Run: script/tests/vln-dispatch-pool.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject=$here/../../home/dot_claude/skills/vln-dispatch/executable_pool.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# macOS mktemp hands back /var/..., which git reports as /private/var/...
work=$(cd "$work" && pwd -P)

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

state=$work/state
export VLN_DISPATCH_STATE=$state NOW=1765400000

pool() { "$subject" "$@"; }
# Exit status of a pool call, with its output thrown away.
status_of() {
  local rc=0
  pool "$@" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

tab=$(printf '\t')
header="key${tab}kind${tab}repo${tab}checkout${tab}default_branch${tab}due${tab}note"
# A board row from its seven fields.
row() {
  local IFS=$tab
  echo "$*"
}
# Write a board file: header, then the given rows.
board() {
  local file=$1
  shift
  echo "$header" >"$file"
  if [ $# -gt 0 ]; then printf '%s\n' "$@" >>"$file"; fi
}

# A checkout with an origin, so origin/main exists.
make_repo() {
  local name=$1
  git init -q --bare -b main "$work/origin/$name.git"
  git init -q -b main "$work/src/$name"
  git -C "$work/src/$name" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "$work/src/$name" remote add origin "$work/origin/$name.git"
  git -C "$work/src/$name" push -q origin main
}
make_repo alpha

echo 'usage'
check 'no subcommand' 2 "$(status_of)"
check 'unknown subcommand' 2 "$(status_of frobnicate)"

echo 'slots'
check 'slots 3 accepted' 'slots 3' "$(pool slots 3)"
check 'slots file written' 3 "$(cat "$state/slots")"
check 'slots 0 rejected' 2 "$(status_of slots 0)"
check 'slots 51 rejected' 2 "$(status_of slots 51)"
check 'slots abc rejected' 2 "$(status_of slots abc)"
check 'slots missing rejected' 2 "$(status_of slots)"
check 'slots kept after a rejection' 3 "$(cat "$state/slots")"

echo 'outcome'
pool outcome VLN-14071 blocked Eligible: 2026-12-16
check 'outcome line' 'outcome=blocked' "$(sed -n 1p "$state/outcomes/VLN-14071")"
check 'outcome time' "at=$NOW" "$(grep '^at=' "$state/outcomes/VLN-14071")"
check 'outcome detail' 'detail=Eligible: 2026-12-16' "$(grep '^detail=' "$state/outcomes/VLN-14071")"
check 'outcome bad key' 2 "$(status_of outcome vln-1 'done')"
check 'outcome bad value' 2 "$(status_of outcome VLN-1 finished)"
check 'outcome missing value' 2 "$(status_of outcome VLN-1)"
check 'start-failed accepted' 0 "$(status_of outcome VLN-2 start-failed boom)"
pool outcome VLN-14071 'done'
check 'latest outcome wins' 'outcome=done' "$(sed -n 1p "$state/outcomes/VLN-14071")"
check 'no detail is empty' 'detail=' "$(grep '^detail=' "$state/outcomes/VLN-14071")"
for o in 'done' awaiting-deployment blocked already-fixed someone-else oracle wont-fix stopped; do
  check "outcome $o accepted" 0 "$(status_of outcome VLN-3 "$o")"
done

echo 'enqueue'
good=$work/good.tsv
board "$good" \
  "$(row VLN-14071 queue persona-id/alpha "$work/src/alpha" main 2026-12-13 'js-yaml')" \
  "$(row VLN-12000 adopt persona-id/alpha "$work/src/alpha" main '' '')" \
  "$(row VLN-12001 manual '' '' '' 2026-12-20 'several repos')" \
  "$(row VLN-12002 skip '' '' '' '' 'worked by hand')"
check 'good board accepted' 0 "$(status_of enqueue "$good")"
check 'board installed' "$(cat "$good")" "$(cat "$state/board.tsv")"

# Each bad board is rejected with the line and reason, and the board stays.
reject() {
  local label=$1 message=$2 file=$work/bad.tsv
  shift 2
  board "$file" "$@"
  local out rc=0
  out=$(pool enqueue "$file" 2>&1 >/dev/null) || rc=$?
  check "$label exits 2" 2 "$rc"
  check "$label message" "enqueue: $message" "$out"
  check "$label keeps the board" "$(cat "$good")" "$(cat "$state/board.tsv")"
}
ok_row=$(row VLN-1 queue persona-id/alpha "$work/src/alpha" main '' '')
reject 'unknown kind' 'line 3: unknown kind: later' "$ok_row" "$(row VLN-2 later '' '' '' '' '')"
reject 'six fields' 'line 2: expected 7 fields, got 6' "VLN-1${tab}skip${tab}${tab}${tab}${tab}"
reject 'lowercase key' 'line 2: bad key: vln-1' "$(row vln-1 skip '' '' '' '' '')"
reject 'relative checkout' 'line 2: checkout must be an absolute path: src/alpha' "$(row VLN-1 queue persona-id/alpha src/alpha main '' '')"
reject 'queue row without repo' 'line 2: queue and adopt rows need repo, checkout and default_branch' "$(row VLN-1 queue '' "$work/src/alpha" main '' '')"
reject 'bad repo' 'line 2: bad repo: alpha' "$(row VLN-1 queue alpha "$work/src/alpha" main '' '')"
reject 'bad due date' 'line 2: bad due date: 12/13' "$(row VLN-1 skip '' '' '' 12/13 '')"
reject 'duplicate key' 'line 3: duplicate key: VLN-1' "$ok_row" "$ok_row"
reject 'carriage return' 'line 2: carriage return' "$ok_row"$'\r'
bad_header=$work/bad-header.tsv
printf 'key\tkind\n' >"$bad_header"
check 'bad header message' 'enqueue: line 1: bad header' "$(pool enqueue "$bad_header" 2>&1 >/dev/null || true)"
: >"$work/empty.tsv"
check 'empty board message' 'enqueue: line 1: empty board' "$(pool enqueue "$work/empty.tsv" 2>&1 >/dev/null || true)"
check 'missing board file' 2 "$(status_of enqueue "$work/nope.tsv")"
check 'header-only board accepted' 0 "$(board "$work/h.tsv" && status_of enqueue "$work/h.tsv")"
board "$work/blank.tsv" "$ok_row" ''
check 'trailing blank line accepted' 0 "$(status_of enqueue "$work/blank.tsv")"
pool enqueue "$good" >/dev/null

echo 'enqueue re-queues an ended ticket'
mkdir -p "$state/started"
printf 'repo=persona-id/alpha\n' >"$state/started/VLN-14071"
pool outcome VLN-14071 blocked 'Eligible: 2026-12-16'
pool enqueue "$good" >/dev/null
check 'outcome cleared' no "$([ -e "$state/outcomes/VLN-14071" ] && echo yes || echo no)"
check 'started cleared' no "$([ -e "$state/started/VLN-14071" ] && echo yes || echo no)"
check 'outcome kept in history' "outcome=blocked" "$(sed -n 1p "$state/history/VLN-14071.$NOW.outcome")"
check 'started kept in history' "repo=persona-id/alpha" "$(sed -n 1p "$state/history/VLN-14071.$NOW.started")"
# A queue row whose worktree still exists is being worked: left alone.
printf 'repo=persona-id/alpha\n' >"$state/started/VLN-14071"
git -C "$work/src/alpha" worktree add -q "$work/src/alpha__worktrees/vln-14071" -b vln-14071
pool enqueue "$good" >/dev/null
check 'live worktree keeps started' yes "$([ -e "$state/started/VLN-14071" ] && echo yes || echo no)"
git -C "$work/src/alpha" worktree remove "$work/src/alpha__worktrees/vln-14071"
git -C "$work/src/alpha" branch -q -D vln-14071
# Rows of other kinds never clear anything.
pool outcome VLN-12000 'done'
pool enqueue "$good" >/dev/null
check 'adopt row keeps its outcome' yes "$([ -e "$state/outcomes/VLN-12000" ] && echo yes || echo no)"

echo 'status'
check 'not running exits 3' 3 "$(status_of status)"
check 'not running says so' 'pool not running' "$(pool status | tail -1)"
check 'no view yet' 'no view yet' "$(pool status | head -1)"
echo 'VLN pool  slots 0/3' >"$state/view.txt"
check 'prints the view' 'VLN pool  slots 0/3' "$(pool status | head -1)"
sleep 300 &
sleeper=$!
echo "$sleeper" >"$state/pool.pid"
check 'running exits 0' 0 "$(status_of status)"
check 'running says pid' "pool running (pid $sleeper)" "$(pool status | tail -1)"
kill "$sleeper"
wait "$sleeper" 2>/dev/null || true
check 'stale pid exits 3' 3 "$(status_of status)"
rm -f "$state/pool.pid"

if [ "$failures" -gt 0 ]; then
  printf '  %d failure(s)\n' "$failures"
  exit 1
fi
