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

# --- The tick ---------------------------------------------------------------

# A fake herdr: `agent list` and `workspace list` print the JSON in the
# HERDR_AGENTS and HERDR_WORKSPACES files, or fail when HERDR_FAIL=1.
cat >"$work/herdr" <<'FAKE'
#!/usr/bin/env bash
[ "${HERDR_FAIL:-}" = 1 ] && { echo '{"error":{"code":"down"}}' >&2; exit 1; }
case "$1 $2" in
  'agent list') cat "$HERDR_AGENTS" ;;
  'workspace list') cat "$HERDR_WORKSPACES" ;;
  *) echo "unexpected herdr call: $*" >&2; exit 1 ;;
esac
FAKE
# A fake gh: `pr list ... --head <branch> ...` prints $GH_DIR/<branch>.json, or
# [] when there is none; every call is logged; GH_FAIL=1 fails it.
cat >"$work/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$GH_CALLS"
[ "${GH_FAIL:-}" = 1 ] && { echo 'HTTP 502' >&2; exit 1; }
head=
while [ $# -gt 0 ]; do
  [ "$1" = --head ] && head=$2
  shift
done
if [ -f "$GH_DIR/$head.json" ]; then cat "$GH_DIR/$head.json"; else echo '[]'; fi
FAKE
# A fake add-worktree.sh: logs its inputs and makes the worktree the way the
# real one does, from the directory the pool runs it in; ADD_FAIL=1 fails it.
cat >"$work/add-worktree" <<'FAKE'
#!/usr/bin/env bash
printf 'BRANCH=%s LABEL=%s BASE=%s NO_FOCUS=%s PROMPT_FILE=%s PWD=%s\n' \
  "$BRANCH" "$LABEL" "$BASE" "$NO_FOCUS" "$PROMPT_FILE" "$PWD" >>"$ADD_CALLS"
[ "${ADD_FAIL:-}" = 1 ] && { echo 'add-worktree: branch is already checked out' >&2; exit 1; }
git worktree add -q "${PWD}__worktrees/$BRANCH" -b "$BRANCH" "$BASE" || exit 1
echo "agent $BRANCH in pane w9:p1"
FAKE
chmod +x "$work/herdr" "$work/gh" "$work/add-worktree"
export HERDR_BIN=$work/herdr GH_BIN=$work/gh ADD_WORKTREE=$work/add-worktree
export HERDR_AGENTS=$work/agents.json HERDR_WORKSPACES=$work/workspaces.json
export GH_DIR=$work/gh-prs GH_CALLS=$work/gh-calls ADD_CALLS=$work/add-calls

# Start a scenario from nothing: no state, no PRs, no workers, no calls.
fresh() {
  rm -rf "$state" "$GH_DIR"
  mkdir -p "$state" "$GH_DIR"
  : >"$GH_CALLS"
  : >"$ADD_CALLS"
  workspaces
  agents
  unset HERDR_FAIL GH_FAIL ADD_FAIL
}
# herdr workspaces, each "id|label|checkout_path".
workspaces() {
  local spec id label path out='[]'
  for spec in "$@"; do
    IFS='|' read -r id label path <<<"$spec"
    out=$(jq -c --arg i "$id" --arg l "$label" --arg p "$path" \
      '. + [{workspace_id: $i, label: $l, worktree: (if $p == "" then null else {checkout_path: $p} end)}]' <<<"$out")
  done
  jq -n --argjson w "$out" '{result: {workspaces: $w}}' >"$HERDR_WORKSPACES"
}
# claude agents, each "workspace_id|agent_status|state label for that status".
agents() {
  local spec ws st label out='[]'
  for spec in "$@"; do
    IFS='|' read -r ws st label <<<"$spec"
    out=$(jq -c --arg w "$ws" --arg s "$st" --arg l "$label" \
      '. + [{agent: "claude", workspace_id: $w, agent_status: $s, pane_id: ($w + ":p1")}
            + (if $l == "" then {} else {state_labels: {($s): $l}} end)]' <<<"$out")
  done
  jq -n --argjson a "$out" '{result: {agents: $a}}' >"$HERDR_AGENTS"
}
# A PR for a ticket's branch: pr VLN-1 MERGED|OPEN|CLOSED <url>
pr() {
  printf '[{"state":"%s","url":"%s"}]\n' "$2" "$3" >"$GH_DIR/$(echo "$1" | tr '[:upper:]' '[:lower:]').json"
}
run_once() { pool run --once >"$work/run.out" 2>&1 || echo "run --once exited $?" >>"$work/run.out"; }
tick_state() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$state/tick.tsv"; }
tick_slot() { awk -F'\t' -v k="$1" '$1 == k { print $3 }' "$state/tick.tsv"; }
tick_detail() { awk -F'\t' -v k="$1" '$1 == k { print $4 }' "$state/tick.tsv"; }
started_branches() { sed -n 's/^BRANCH=\([^ ]*\) .*/\1/p' "$ADD_CALLS" | paste -sd' ' -; }
view() { cat "$state/view.txt"; }
# The view's header without its clock.
view_header() { head -1 "$state/view.txt" | sed -E 's/  [0-9]{2}:[0-9]{2}:[0-9]{2}//'; }
# The line number of a section heading, or 0.
section_at() { grep -nx "$1" "$state/view.txt" | cut -d: -f1 | head -1 | grep . || echo 0; }
add_calls() { wc -l <"$ADD_CALLS" | tr -d ' '; }
gh_calls_for() { grep -c -- "--head $1 " "$GH_CALLS" || true; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
wt() { echo "$work/src/$1__worktrees/$2"; }
q() { row "$1" queue "persona-id/$2" "$work/src/$2" main "${3:-}" ''; }

for r in bravo charlie delta echo foxtrot golf hotel; do make_repo "$r"; done

echo 'tick: filling slots'
fresh
pool slots 2 >/dev/null
board "$work/b.tsv" "$(q VLN-1 alpha 2026-12-13)" "$(q VLN-2 alpha 2026-12-14)" "$(q VLN-3 bravo 2026-12-15)" "$(q VLN-4 charlie 2026-12-16)"
pool enqueue "$work/b.tsv"
run_once
check 'starts in board order, one per repo' 'vln-1 vln-3' "$(started_branches)"
check 'add-worktree inputs' "BRANCH=vln-1 LABEL=VLN-1 BASE=origin/main NO_FOCUS=1 PROMPT_FILE=$state/prompts/VLN-1.md PWD=$work/src/alpha" \
  "$(sed -n 1p "$ADD_CALLS")"
check 'prompt names the ticket' 'Use the fix-vuln skill on VLN-1 (/fix-vuln VLN-1).' "$(sed -n 1p "$state/prompts/VLN-1.md")"
check 'prompt gives the outcome command' \
  "VLN_DISPATCH_STATE='$state' ~/.claude/skills/vln-dispatch/pool.sh outcome VLN-1 <outcome> [detail]" \
  "$(tail -1 "$state/prompts/VLN-1.md")"
check 'started record' 'repo=persona-id/alpha' "$(grep '^repo=' "$state/started/VLN-1")"
check 'started record not adopted' 'adopted=0' "$(grep '^adopted=' "$state/started/VLN-1")"
check 'started time' "started=$NOW" "$(grep '^started=' "$state/started/VLN-1")"
check 'just started counts as running' running "$(tick_state VLN-1)"
check 'running holds a slot' 1 "$(tick_slot VLN-1)"
run_once
check 'no new starts when full' 2 "$(add_calls)"

echo 'tick: worker states'
workspaces "w1|VLN-1|$(wt alpha vln-1)" "w3|VLN-3|$(wt bravo vln-3)"
agents 'w1|working|' 'w3|idle|blocked: which major?'
run_once
check 'working agent is running' running "$(tick_state VLN-1)"
check 'blocked: label is waiting' waiting "$(tick_state VLN-3)"
agents 'w1|working|' 'w3|blocked|'
run_once
check 'blocked agent is waiting' waiting "$(tick_state VLN-3)"
agents 'w1|working|' 'w3|done|'
run_once
check 'idle with no PR is waiting' waiting "$(tick_state VLN-3)"
agents 'w1|working|' 'w3|idle|' 'w3|working|'
run_once
check 'any working agent of several is running' running "$(tick_state VLN-3)"
agents 'w1|working|' 'w3|working|' 'w3|blocked|'
run_once
check 'any waiting agent of several wins' waiting "$(tick_state VLN-3)"
check 'still no new starts' 2 "$(add_calls)"

echo 'tick: an outcome frees the slot'
pool outcome VLN-3 blocked 'Eligible: 2026-12-16'
run_once
check 'outcome is the state' blocked "$(tick_state VLN-3)"
check 'outcome holds no slot' 0 "$(tick_slot VLN-3)"
check 'outcome detail carried' 'Eligible: 2026-12-16' "$(tick_detail VLN-3)"
check 'next repo starts' 'vln-1 vln-3 vln-4' "$(started_branches)"

echo 'tick: a merge frees the repo'
pr VLN-1 MERGED https://github.com/persona-id/alpha/pull/7
run_once
check 'merged state' merged "$(tick_state VLN-1)"
check 'merged holds no slot' 0 "$(tick_slot VLN-1)"
check 'merged detail is the PR' https://github.com/persona-id/alpha/pull/7 "$(tick_detail VLN-1)"
check 'merge recorded' 'merged_url=https://github.com/persona-id/alpha/pull/7' "$(grep '^merged_url=' "$state/started/VLN-1")"
check 'repo next ticket starts' 'vln-1 vln-3 vln-4 vln-2' "$(started_branches)"
before=$(gh_calls_for vln-1)
run_once
check 'merged PR not polled again' "$before" "$(gh_calls_for vln-1)"

echo 'tick: PR states'
workspaces "w1|VLN-1|$(wt alpha vln-1)" "w2|VLN-2|$(wt alpha vln-2)" "w4|VLN-4|$(wt charlie vln-4)"
agents 'w2|idle|' 'w4|idle|'
pr VLN-2 OPEN https://github.com/persona-id/alpha/pull/8
run_once
check 'open PR' pr-open "$(tick_state VLN-2)"
check 'open PR holds a slot' 1 "$(tick_slot VLN-2)"
check 'open PR detail' https://github.com/persona-id/alpha/pull/8 "$(tick_detail VLN-2)"
agents 'w2|idle|blocked: reviewer wants a major bump' 'w4|idle|'
run_once
check 'open PR, waiting' pr-open-waiting "$(tick_state VLN-2)"
pr VLN-4 CLOSED https://github.com/persona-id/charlie/pull/3
run_once
check 'closed PR' pr-closed "$(tick_state VLN-4)"
check 'closed PR holds a slot' 1 "$(tick_slot VLN-4)"

echo 'tick: stalled and vanished workers'
rm -f "$GH_DIR/vln-4.json"
agents 'w2|idle|'
run_once
check 'worktree, no agent: stalled' stalled "$(tick_state VLN-4)"
check 'stalled holds a slot' 1 "$(tick_slot VLN-4)"
workspaces "w2|VLN-2|$(wt alpha vln-2)"
git -C "$work/src/charlie" worktree remove "$(wt charlie vln-4)"
run_once
check 'nothing left: vanished' vanished "$(tick_state VLN-4)"
check 'vanished holds no slot' 0 "$(tick_slot VLN-4)"

echo 'tick: a stopped worker with an open PR keeps its repo'
fresh
pool slots 5 >/dev/null
board "$work/b.tsv" "$(q VLN-20 delta)" "$(q VLN-21 delta)"
pool enqueue "$work/b.tsv"
run_once
pool outcome VLN-20 stopped 'branch diverged'
pr VLN-20 OPEN https://github.com/persona-id/delta/pull/1
run_once
check 'stopped state' stopped "$(tick_state VLN-20)"
check 'stopped with open PR holds the slot' 1 "$(tick_slot VLN-20)"
check 'its repo stays busy' vln-20 "$(started_branches)"
# It holds a slot, so the view has to say so where slots are explained: in
# flight, not under finished, where it could scroll out of sight.
check 'slot-holding stop is in flight, waiting on Ian' 1 \
  "$(sed -n '/^in flight$/,/^[a-z]/p' "$state/view.txt" | grep -c '^  VLN-20 .*waiting on you, stopped: branch diverged$')"
check 'slot-holding stop is not under finished' 0 "$(section_at finished)"
check 'slot-holding stop is not counted as ended' 'VLN pool  slots 1/5  queued 1  done 0  blocked 0  ended 0' "$(view_header)"
pr VLN-20 CLOSED https://github.com/persona-id/delta/pull/1
run_once
check 'stopped without open PR frees the repo' 'vln-20 vln-21' "$(started_branches)"
check 'once its PR closes, the stop is under finished' 1 \
  "$(sed -n '/^finished$/,/^[a-z]/p' "$state/view.txt" | grep -c '^  VLN-20 .*stopped branch diverged$')"

echo 'tick: adopted tickets'
fresh
pool slots 2 >/dev/null
git -C "$work/src/echo" worktree add -q "$(wt echo vln-30)" -b vln-30
board "$work/b.tsv" "$(row VLN-30 adopt persona-id/echo "$work/src/echo" main '' '')" "$(q VLN-31 echo)" "$(q VLN-32 foxtrot)"
pool enqueue "$work/b.tsv"
run_once
check 'adopted record' 'adopted=1' "$(grep '^adopted=' "$state/started/VLN-30")"
check 'adopted never started' 'vln-32' "$(started_branches)"
check 'adopted holds a slot (stalled: no agent)' 1 "$(tick_slot VLN-30)"
check 'adopted keeps its repo busy' 0 "$(grep -c 'BRANCH=vln-31' "$ADD_CALLS" || true)"

echo 'tick: other worktrees'
fresh
pool slots 5 >/dev/null
git -C "$work/src/bravo" worktree add -q "$(wt bravo vln-40)" -b vln-40
git -C "$work/src/charlie" worktree add -q "$(wt charlie vln-77)" -b vln-77
git -C "$work/src/golf" worktree add -q "$(wt golf VLN-12973)" -b VLN-12973
git -C "$work/src/golf" worktree add -q "$(wt golf vln-8021-metrics)" -b vln-8021-metrics
board "$work/b.tsv" "$(row VLN-40 skip '' '' '' '' 'blocked by hand')" "$(q VLN-41 bravo)" "$(q VLN-42 charlie)" "$(q VLN-43 golf)"
pool enqueue "$work/b.tsv"
run_once
check 'untracked fix-vuln worktree of an open ticket: repo busy' 'vln-42 vln-43' "$(started_branches)"
check 'leftover worktree listed' 1 "$(grep -cx "$(wt charlie vln-77)" "$state/leftovers")"
check 'busy worktree is not a leftover' 0 "$(grep -cx "$(wt bravo vln-40)" "$state/leftovers" || true)"
check 'hand-made worktrees are not leftovers' 0 "$(grep -c golf "$state/leftovers" || true)"

echo 'tick: failed starts'
fresh
pool slots 5 >/dev/null
board "$work/b.tsv" "$(row VLN-50 queue persona-id/gone "$work/src/gone" main '' '')" "$(q VLN-51 hotel)"
pool enqueue "$work/b.tsv"
ADD_FAIL=1 run_once
check 'missing checkout: start-failed' 'outcome=start-failed' "$(sed -n 1p "$state/outcomes/VLN-50")"
check 'missing checkout detail' "detail=no checkout at $work/src/gone" "$(grep '^detail=' "$state/outcomes/VLN-50")"
check 'add-worktree failure: start-failed' 'outcome=start-failed' "$(sed -n 1p "$state/outcomes/VLN-51")"
check 'add-worktree failure detail' 'detail=add-worktree: branch is already checked out' "$(grep '^detail=' "$state/outcomes/VLN-51")"
check 'a failed start holds no started record' no "$(exists "$state/started/VLN-51")"
run_once
check 'a failed start is not retried' 1 "$(add_calls)"
check 'failed start shows in the tick' start-failed "$(tick_state VLN-51)"

echo 'tick: lowering the slots'
fresh
pool slots 3 >/dev/null
board "$work/b.tsv" "$(q VLN-60 alpha)" "$(q VLN-61 bravo)" "$(q VLN-62 charlie)"
pool enqueue "$work/b.tsv"
pool slots 2 >/dev/null
run_once
pool slots 1 >/dev/null
run_once
check 'over the limit: nothing new starts' 2 "$(add_calls)"
check 'over the limit: nobody is dropped' '1 1' "$(tick_slot VLN-60) $(tick_slot VLN-61)"
pool outcome VLN-60 blocked
run_once
check 'at the limit: nothing new starts' 2 "$(add_calls)"
pool outcome VLN-61 blocked
run_once
check 'under the limit: the next starts' 'vln-60 vln-61 vln-62' "$(started_branches)"

echo 'tick: a ticket that left the board'
board "$work/b2.tsv" "$(q VLN-62 charlie)"
pool enqueue "$work/b2.tsv"
run_once
check 'still tracked off the board' blocked "$(tick_state VLN-61)"

# --- The view and the loop ----------------------------------------------------


for r in india juliet kilo; do make_repo "$r"; done

echo 'view'
fresh
pool slots 2 >/dev/null
board "$work/b.tsv" "$(q VLN-101 india 2026-12-13)" "$(q VLN-102 india 2026-12-14)" "$(q VLN-103 juliet)" \
  "$(q VLN-104 kilo 2026-12-20)" "$(row VLN-109 skip '' '' '' '' 'worked by hand')" "$(row VLN-108 manual '' '' '' '' 'several repos')"
pool enqueue "$work/b.tsv"
run_once
check 'next up gives the due date' 1 "$(view | grep -c '^  VLN-104 .*kilo .*due 2026-12-20$')"
workspaces "w1|VLN-101|$(wt india vln-101)" "w3|VLN-103|$(wt juliet vln-103)" "w4|VLN-104|$(wt kilo vln-104)"
agents 'w1|working|' 'w3|working|' 'w4|working|'
pool outcome VLN-103 blocked 'Eligible: 2026-12-16'
run_once
check 'header counts' 'VLN pool  slots 2/2  queued 1  done 0  blocked 1  ended 0' "$(view_header)"
check 'header clock' 1 "$(head -1 "$state/view.txt" | grep -cE '  [0-9]{2}:[0-9]{2}:[0-9]{2}$')"
check 'in flight: running' 1 "$(view | grep -c '^  VLN-101 .*india .*running 0m$')"
check 'next up: repo busy' 1 "$(view | grep -c '^  VLN-102 .*india .*repo busy (VLN-101)$')"
check 'finished: outcome and detail' 1 "$(view | grep -c '^  VLN-103 .*juliet .*blocked Eligible: 2026-12-16$')"
check 'by hand: skip reason' 1 "$(view | grep -c '^  VLN-109 .*worked by hand$')"
check 'by hand: manual reason' 1 "$(view | grep -c '^  VLN-108 .*several repos$')"
check 'sections in order' 1 "$(
  a=$(section_at 'in flight') b=$(section_at 'next up') c=$(section_at 'finished') d=$(section_at 'by hand / skipped')
  [ "$a" -gt 1 ] && [ "$b" -gt "$a" ] && [ "$c" -gt "$b" ] && [ "$d" -gt "$c" ] && echo 1 || echo "$a $b $c $d"
)"
check 'empty cleanup section left out' 0 "$(section_at cleanup)"
NOW=$((NOW + 7200)) run_once
check 'running for 2h' 1 "$(view | grep -c '^  VLN-101 .*running 2h$')"
NOW=$((NOW + 3 * 86400)) run_once
check 'running for 3d' 1 "$(view | grep -c '^  VLN-101 .*running 3d$')"
pool outcome VLN-102 'done'
pool outcome VLN-110 start-failed 'no checkout at /nowhere'
run_once
check 'done counted' 'VLN pool  slots 2/2  queued 0  done 1  blocked 1  ended 1' "$(view_header)"

echo 'view: other worker states'
pr VLN-101 OPEN https://github.com/persona-id/india/pull/5
agents 'w1|idle|blocked: approve a major bump?' 'w4|working|'
run_once
check 'waiting with a PR' 1 "$(view | grep -c '^  VLN-101 .*waiting on you, PR open https://github.com/persona-id/india/pull/5$')"
agents 'w1|idle|' 'w4|working|'
run_once
check 'PR open' 1 "$(view | grep -c '^  VLN-101 .*PR open https://github.com/persona-id/india/pull/5$')"
agents 'w1|idle|' 'w4|idle|'
run_once
check 'waiting on you' 1 "$(view | grep -c '^  VLN-104 .*waiting on you$')"
pr VLN-101 MERGED https://github.com/persona-id/india/pull/5
run_once
check 'merged, deploying' 1 "$(view | grep -c '^  VLN-101 .*merged, deploying$')"
agents
git -C "$work/src/kilo" worktree add -q "$(wt kilo vln-777)" -b vln-777
run_once
check 'stalled goes to cleanup' 1 "$(view | grep -c '^  VLN-104 .*stalled: worker gone (worktree left)$')"
check 'start failure goes to cleanup' 1 "$(view | grep -c '^  VLN-110 .*start failed: no checkout at /nowhere$')"
check 'leftover goes to cleanup' 1 "$(view | grep -cx "  leftover worktree $(wt kilo vln-777)")"
check 'cleanup after next up' 1 "$([ "$(section_at cleanup)" -gt "$(section_at 'in flight')" ] && echo 1 || echo 0)"

echo 'view: stale calls'
pr VLN-104 OPEN https://github.com/persona-id/kilo/pull/9
workspaces "w4|VLN-104|$(wt kilo vln-104)"
agents 'w4|working|'
run_once
check 'not stale' 0 "$(head -1 "$state/view.txt" | grep -c STALE || true)"
HERDR_FAIL=1 run_once
check 'herdr down: stale' 1 "$(head -1 "$state/view.txt" | grep -c 'STALE$')"
check 'herdr down: state kept' pr-open "$(tick_state VLN-104)"
GH_FAIL=1 run_once
check 'gh down: stale' 1 "$(head -1 "$state/view.txt" | grep -c 'STALE$')"
check 'gh down: state kept' pr-open "$(tick_state VLN-104)"
run_once
check 'back up: not stale' 0 "$(head -1 "$state/view.txt" | grep -c STALE || true)"

echo 'view: long sections'
fresh
pool slots 1 >/dev/null
rows=()
for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16; do
  make_repo "r$i"
  rows+=("$(q "VLN-2$i" "r$i")")
done
board "$work/b.tsv" "${rows[@]}"
pool enqueue "$work/b.tsv"
run_once
check 'next up shows ten' 10 "$(awk '/^next up$/ { on = 1; next } /^[^ ]/ { on = 0 } on && /^  VLN-/' "$state/view.txt" | wc -l | tr -d ' ')"
check 'then says how many more' 1 "$(grep -cx '  +5 more' "$state/view.txt")"

echo 'loop'
fresh
pool slots 1 >/dev/null
VLN_DISPATCH_TICK=1 "$subject" run >/dev/null 2>&1 &
loop=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [ -s "$state/view.txt" ] && break
  sleep 0.5
done
check 'loop writes its pid' "$loop" "$(cat "$state/pool.pid" 2>/dev/null)"
check 'loop draws the view' 1 "$(grep -c '^VLN pool' "$state/view.txt" 2>/dev/null || true)"
check 'status sees the loop' 0 "$(status_of status)"
second_rc=0
second=$(pool run 2>&1 >/dev/null) || second_rc=$?
check 'second pool refuses' "pool already running (pid $loop)" "$second"
check 'second pool exits 1' 1 "$second_rc"
check 'refusal leaves the pid file' "$loop" "$(cat "$state/pool.pid" 2>/dev/null)"
kill -TERM "$loop"
wait "$loop" 2>/dev/null || true
check 'pid file removed on exit' no "$(exists "$state/pool.pid")"
check 'status after exit' 3 "$(status_of status)"
check 'run with a bad flag' 2 "$(status_of run --twice)"

if [ "$failures" -gt 0 ]; then
  printf '  %d failure(s)\n' "$failures"
  exit 1
fi
