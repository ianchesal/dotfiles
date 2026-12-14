#!/usr/bin/env bash
#
# Tests for home/dot_claude/skills/watch-pr/executable_wait.sh. Drives the
# waiter against a fake gh that serves canned PR snapshots from a scratch dir,
# so nothing talks to GitHub.
#
# Run: script/tests/watch-pr-wait.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject=$here/../../home/dot_claude/skills/watch-pr/executable_wait.sh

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

# A fake gh. Each `pr view` is one poll and bumps $FIX/polls. Every call
# answers from $FIX/<name>.<poll>.json, falling back to the nearest earlier
# poll's file and then to $FIX/<name>.json, and applies --jq to it the way gh
# does (strings raw, objects compact). A commit's status history also bumps
# $FIX/status-calls, so a test can check it was never fetched.
#
# Every call fails while $FIX/fail exists, and every `pr view` after the Nth
# when $FIX/fail-after holds N. Each `pr view` writes its epoch second to
# $FIX/viewed-at. $FIX/slow holding N makes the reviews call take N seconds,
# as a long paginated thread does.
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2" != 'api user' ] || { echo me; exit 0; }
[ ! -e "$FIX/fail" ] || { echo 'HTTP 502: Bad Gateway' >&2; exit 1; }
echo 'hint: use gh event listen' >&2
expr=.
prev=
for arg in "$@"; do
  [ "$prev" != --jq ] || expr=$arg
  prev=$arg
done
case "$*" in
  'pr view '*)
    polls=$(cat "$FIX/polls" 2>/dev/null || echo 0)
    if [ -e "$FIX/fail-after" ] && [ "$polls" -ge "$(cat "$FIX/fail-after")" ]; then
      echo 'HTTP 502: Bad Gateway' >&2
      exit 1
    fi
    echo $((polls + 1)) >"$FIX/polls"
    date +%s >"$FIX/viewed-at"
    name=view
    ;;
  *'/issues/'*'/comments '*) name=issues ;;
  *'/reviews '*)
    [ ! -e "$FIX/slow" ] || sleep "$(cat "$FIX/slow")"
    name=reviews
    ;;
  *'/pulls/'*'/comments '*) name=inline ;;
  *'/commits/'*'/statuses'*) echo x >>"$FIX/status-calls"; name=statuses ;;
  *) echo "fake gh: unexpected call: $*" >&2; exit 64 ;;
esac
poll=$(cat "$FIX/polls")
file=$FIX/$name.json
for ((k = poll; k >= 1; k--)); do
  if [ -e "$FIX/$name.$k.json" ]; then file=$FIX/$name.$k.json; break; fi
done
[ -e "$file" ] || { echo '[]' | jq -rc "$expr"; exit 0; }
jq -rc "$expr" "$file"
FAKE
chmod +x "$work/bin/gh"

pr=https://github.com/acme/app/pull/7
since=2026-11-24T12:00:00Z
earlier=2026-11-24T11:50:00Z
before=2026-11-24T11:59:00Z
after=2026-11-24T12:01:00Z
later=2026-11-24T12:05:00Z

# view <file> <state> <head> <mergeable> <check>... -- write a `pr view` answer.
view() {
  local file=$1 state=$2 head=$3 mergeable=$4
  shift 4
  local checks
  checks=$(printf '%s\n' "$@" | jq -s -c .)
  printf '{"state":"%s","headRefOid":"%s","mergeable":"%s","statusCheckRollup":%s}\n' \
    "$state" "$head" "$mergeable" "$checks" >"$fix/$file"
}
# run <status> <conclusion> <completedAt> <name> -- a GitHub Actions check run.
run_check() {
  printf '{"__typename":"CheckRun","name":"%s","status":"%s","conclusion":"%s","completedAt":"%s","detailsUrl":"https://ci/%s"}' \
    "$4" "$1" "$2" "$3" "$4"
}
# status <state> <startedAt> <context> -- a commit status, as Buildkite sends.
status_check() {
  printf '{"__typename":"StatusContext","context":"%s","state":"%s","startedAt":"%s","targetUrl":"https://bk/%s"}' \
    "$3" "$1" "$2" "$3"
}
# posts <file> <context> <state> <created_at>... -- a commit's status history,
# one post per triple, newest first as GitHub returns it.
posts() {
  local file=$1
  shift
  while [ "$#" -ge 3 ]; do
    printf '{"context":"%s","state":"%s","created_at":"%s"}\n' "$1" "$2" "$3"
    shift 3
  done | jq -s -c . >"$fix/$file"
}
# comment <file> <author> <at> <url> [review state] -- one activity item.
comment() {
  if [ -n "${5:-}" ]; then
    printf '[{"user":{"login":"%s"},"submitted_at":"%s","html_url":"%s","state":"%s"}]\n' "$2" "$3" "$4" "$5" >"$fix/$1"
  else
    printf '[{"user":{"login":"%s"},"updated_at":"%s","html_url":"%s"}]\n' "$2" "$3" "$4" >"$fix/$1"
  fi
}

fresh() {
  fix=$work/fix.$1
  mkdir -p "$fix"
}

# wait_for <max seconds> [args...] -- run the waiter, polling every $interval
# seconds. Sets $rc, $out (every line but `since`), $next (the time on the
# `since` line, empty without one) and $last (the last line).
interval=0
wait_for() {
  local max=$1
  shift
  rc=0
  FIX=$fix GH_BIN=$work/bin/gh PR_WAIT_INTERVAL=$interval PR_WAIT_MAX=$max \
    "$subject" "$@" >"$work/out" 2>"$work/err" || rc=$?
  out=$(grep -v '^since ' "$work/out" || true)
  next=$(sed -n 's/^since //p' "$work/out")
  last=$(tail -n 1 "$work/out")
}

# stamp <epoch> -- the GitHub timestamp for an epoch second.
stamp() { jq -nr --argjson t "$1" '$t | todate'; }
# within <timestamp> <lo epoch> <hi epoch> -- "yes" when lo <= timestamp <= hi.
within() {
  local t
  t=$(jq -nr --arg t "$1" '$t | fromdate' 2>/dev/null) || t=
  if [ -n "$t" ] && [ "$t" -ge "$2" ] && [ "$t" -le "$3" ]; then echo yes; else echo "no: '$1'"; fi
}

echo "watch-pr-wait"

# --- arguments ------------------------------------------------------------
fresh args
wait_for 0 https://github.com/acme/app
check "rejects a URL that isn't a PR" "2" "$rc"
wait_for 0 "$pr" yesterday
check "rejects a since that isn't ISO-8601 UTC" "2" "$rc"
check "bad arguments print no since line" "" "$next"

# --- quiet PR: timeout ----------------------------------------------------
fresh quiet
view view.json OPEN aaa MERGEABLE "$(run_check COMPLETED SUCCESS "$before" build)"
comment issues.json alice "$before" https://c/1
wait_for 0 "$pr" "$since"
check "nothing newer than since times out with exit 8" "8:timeout" "$rc:$out"
check "and ends with the since line" "since" "${last%% *}"
check "gh's stderr hint stays out of the output" "" "$(cat "$work/err")"

# --- merged or closed -----------------------------------------------------
fresh merged
view view.json MERGED aaa UNKNOWN
wait_for 0 "$pr" "$since"
check "a merged PR reports its state" "0:state MERGED" "$rc:$out"

# --- activity by others, not by me ----------------------------------------
fresh activity
view view.json OPEN aaa MERGEABLE
comment issues.json me "$after" https://c/mine
comment inline.json alice "$after" https://c/line
comment reviews.json bob "$after" https://r/1 CHANGES_REQUESTED
wait_for 0 "$pr" "$since"
check "reports reviews and line comments by others, skips my own" \
  "review bob CHANGES_REQUESTED https://r/1|inline alice https://c/line" "$(printf '%s' "$out" | tr '\n' '|')"

fresh edited
view view.json OPEN aaa MERGEABLE
comment issues.json 'claude[bot]' "$after" https://c/sticky
wait_for 0 "$pr" "$since"
check "a comment edited after since counts (bots update sticky comments)" \
  "comment claude[bot] https://c/sticky" "$out"

# --- checks -----------------------------------------------------------------
fresh failed
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED FAILURE "$before" old-fail)" \
  "$(run_check COMPLETED TIMED_OUT "$after" unit)" \
  "$(run_check IN_PROGRESS '' '' lint)"
wait_for 0 "$pr" "$since"
check "a check that failed after since wakes at once; an older failure doesn't" \
  "failed unit https://ci/unit" "$out"

fresh buildkite
view view.json OPEN aaa MERGEABLE "$(status_check FAILURE "$after" buildkite/app)"
wait_for 0 "$pr" "$since"
check "a failing commit status (Buildkite) counts as a failed check" \
  "failed buildkite/app https://bk/buildkite/app|checks-done pass=0 fail=1" "$(printf '%s' "$out" | tr '\n' '|')"

fresh all-done
view view.1.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check PENDING "$before" buildkite/app)"
view view.2.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check SUCCESS "$after" buildkite/app)"
wait_for 5 "$pr" "$since"
check "the last pending check finishing reports checks-done" "0:checks-done pass=2 fail=0" "$rc:$out"
check "it took a second poll to see it" "2" "$(cat "$fix/polls")"

fresh skipped
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(run_check COMPLETED SKIPPED "$after" claude)"
wait_for 0 "$pr" "$since"
check "a skipped check finishing (comment-triggered workflows) doesn't wake" "8:timeout" "$rc:$out"

# --- commit statuses count from when they entered their current state ---------
# Some posters re-post an unchanged status on a timer (persona-kubernetes'
# deploy-freeze sweep). The rollup only carries the latest post's time, so the
# waiter reads the commit's status history to find when the state last changed.
freeze=deploy-freeze/rollout

fresh repost
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check SUCCESS "$later" $freeze)"
posts statuses.json $freeze success "$later" $freeze success "$before" $freeze pending "$earlier"
wait_for 0 "$pr" "$since"
check "re-posting an unchanged status after since doesn't wake" "8:timeout" "$rc:$out"

fresh status-finished
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check SUCCESS "$later" $freeze)"
posts statuses.json $freeze success "$later" $freeze pending "$earlier"
wait_for 0 "$pr" "$since"
check "a status going pending -> success after since wakes" "0:checks-done pass=2 fail=0" "$rc:$out"

fresh status-flipped
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check FAILURE "$later" $freeze)"
posts statuses.json $freeze failure "$later" $freeze success "$after" $freeze success "$before"
wait_for 0 "$pr" "$since"
check "a status going success -> failure after since wakes" \
  "failed $freeze https://bk/$freeze|checks-done pass=1 fail=1" "$(printf '%s' "$out" | tr '\n' '|')"

fresh status-still-failing
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$before" build)" "$(status_check FAILURE "$later" $freeze)"
posts statuses.json $freeze failure "$later" $freeze failure "$before" $freeze success "$earlier"
wait_for 0 "$pr" "$since"
check "re-posting a failure that predates since doesn't wake" "8:timeout" "$rc:$out"

fresh run-despite-repost
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$after" build)" "$(status_check SUCCESS "$later" $freeze)"
posts statuses.json $freeze success "$later" $freeze success "$before"
wait_for 0 "$pr" "$since"
check "a check run finishing after since still wakes beside a re-posted status" \
  "0:checks-done pass=2 fail=0" "$rc:$out"

fresh status-pending
view view.json OPEN aaa MERGEABLE \
  "$(run_check COMPLETED SUCCESS "$after" build)" "$(status_check PENDING "$later" $freeze)"
posts statuses.json $freeze pending "$later"
wait_for 0 "$pr" "$since"
check "a pending status keeps the waiter waiting" "8:timeout" "$rc:$out"

fresh no-statuses
view view.json OPEN aaa MERGEABLE "$(run_check COMPLETED SUCCESS "$after" build)"
wait_for 0 "$pr" "$since"
check "with no commit statuses, a finished check run wakes" "0:checks-done pass=1 fail=0" "$rc:$out"
check "and the status history is never fetched" "0" "$(cat "$fix/status-calls" 2>/dev/null | wc -l | tr -d ' ')"

# --- head and mergeability compare with the first poll -----------------------
fresh head
view view.1.json OPEN aaa MERGEABLE
view view.2.json OPEN bbb MERGEABLE
wait_for 5 "$pr" "$since"
check "a push while waiting reports the new head" "head bbb" "$out"

fresh conflict
view view.1.json OPEN aaa MERGEABLE
view view.2.json OPEN aaa CONFLICTING
wait_for 5 "$pr" "$since"
check "becoming unmergeable while waiting reports conflict" "conflict" "$out"

fresh known-conflict
view view.json OPEN aaa CONFLICTING
wait_for 0 "$pr" "$since"
check "a conflict that was already there doesn't wake" "8:timeout" "$rc:$out"

# --- gh failing ---------------------------------------------------------------
fresh gh-down
view view.json OPEN aaa MERGEABLE
touch "$fix/fail"
wait_for 60 "$pr" "$since"
check "gh failing every poll gives up with exit 1" "1" "$rc"
check "and shows gh's error" "1" "$(grep -c 'HTTP 502' "$work/err")"
check "and ends with the since it was given, having never looked" "since $since" "$last"

fresh gh-flaky
view view.json OPEN aaa MERGEABLE
echo 1 >"$fix/fail-after"
interval=1
t0=$(date +%s)
wait_for 60 "$pr" "$since"
interval=0
check "gh failing after a good poll gives up with exit 1" "1" "$rc"
check "and its since comes from the good poll, not the failed ones" "yes" "$(within "$next" $((t0 - 5)) $((t0 - 3)))"

# --- the since line: where the next run starts --------------------------------
fresh since-event
view view.json OPEN aaa MERGEABLE
comment reviews.json bob "$after" https://r/1 COMMENTED
t0=$(date +%s)
wait_for 0 "$pr" "$since"
t1=$(date +%s)
check "an event exit ends with the since line" "0:since" "$rc:${last%% *}"
check "dated 5s before the waiter's last look" "yes" "$(within "$next" $((t0 - 5)) $((t1 - 5)))"

fresh since-floor
view view.json OPEN aaa MERGEABLE
wait_for 0 "$pr" 2099-01-01T00:00:00Z
check "since never moves back past the one it was given" "8:2099-01-01T00:00:00Z" "$rc:$next"

# The re-arm gap as it hit https://github.com/persona-id/persona-infra-dashboard/pull/2412
# on 2026-12-14. Run 1 wakes on a bot review. A Buildkite job fails while run
# 1's snapshot is still reading reviews, so run 1 never sees it, and the session
# then takes a fresh `date`. The build finishes minutes later; its second
# failure post doesn't move the status's time, which stays at the first.
fresh gap
view view.1.json OPEN aaa MERGEABLE "$(status_check PENDING "$earlier" buildkite/app)"
posts statuses.1.json buildkite/app pending "$earlier"
comment reviews.json 'cursor[bot]' "$after" https://r/bot COMMENTED
echo 2 >"$fix/slow"
wait_for 0 "$pr" "$since"
check "run 1 wakes on the bot review" "0:review cursor[bot] COMMENTED https://r/bot" "$rc:$out"
armed=$next
looked=$(cat "$fix/viewed-at")
failed_at=$(stamp $((looked + 1)))
finished_at=$(stamp $((looked + 240)))
fresh_date=$(date -u +%Y-%m-%dT%H:%M:%SZ)
check "the job failed after run 1 read the checks, and before the fresh date" "yes" \
  "$(if [[ $failed_at < $fresh_date ]]; then echo yes; else echo "no: $failed_at $fresh_date"; fi)"
rm "$fix/slow"
view view.2.json OPEN aaa MERGEABLE "$(status_check FAILURE "$finished_at" buildkite/app)"
posts statuses.2.json buildkite/app failure "$finished_at" buildkite/app failure "$failed_at" \
  buildkite/app pending "$earlier"
wait_for 0 "$pr" "$fresh_date"
check "re-armed with the fresh date, run 2 never reports the failure (the old step 3)" "8:timeout" "$rc:$out"
wait_for 0 "$pr" "$armed"
check "re-armed with run 1's since, run 2 reports it" \
  "0:failed buildkite/app https://bk/buildkite/app|checks-done pass=0 fail=1" "$rc:$(printf '%s' "$out" | tr '\n' '|')"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
