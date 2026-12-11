#!/usr/bin/env bash
#
# vln-dispatch's worker pool: keeps up to N fix-vuln workers running in herdr,
# one per repo, over the board of VLN tickets the /vln-dispatch skill writes,
# and draws an at-a-glance view of where every ticket is.
#
# Claude reads Jira (only Claude can, through the Atlassian MCP) and hands this
# script a board; the script never sees Jira. Workers record how they ended
# with `outcome`. Design: docs/superpowers/specs/2026-12-11-vln-dispatch-design.md
# in the dotfiles repo.
#
# Subcommands:
#   enqueue <board.tsv>         validate a board and install it
#   slots <N>                   how many workers may run at once (1-50)
#   outcome <VLN-N> <outcome> [detail...]
#                               record how a worker's work on a ticket ended
#   status                      print the last view; exit 0 if a pool runs, 3 if not
#   run [--once]                the pool loop (--once: one tick, no lock)
#
# Seams, for script/tests/vln-dispatch-pool.test.sh:
#   VLN_DISPATCH_STATE -- state dir (default $XDG_STATE_HOME/vln-dispatch,
#                         else ~/.local/state/vln-dispatch)
#   VLN_DISPATCH_TICK  -- seconds between ticks (default 60)
#   HERDR_BIN          -- herdr executable (default $HERDR_BIN_PATH, else herdr)
#   GH_BIN             -- gh executable (default gh)
#   ADD_WORKTREE       -- worker starter (default ~/.config/herdr/add-worktree.sh)
#   NOW                -- the time, in epoch seconds (default: date +%s)
#
# bash 3.2 compatible: no mapfile, no associative arrays.

set -uo pipefail

state=${VLN_DISPATCH_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/vln-dispatch}
header=$(printf 'key\tkind\trepo\tcheckout\tdefault_branch\tdue\tnote')
outcomes='done awaiting-deployment blocked already-fixed someone-else oracle wont-fix stopped start-failed'
# herdr injects its binary path, but a brew upgrade under a running server
# leaves it pointing at a deleted Cellar path -- fall back to PATH.
herdr=${HERDR_BIN:-${HERDR_BIN_PATH:-herdr}}
[ -x "$herdr" ] || herdr=herdr
gh=${GH_BIN:-gh}
add_worktree=${ADD_WORKTREE:-$HOME/.config/herdr/add-worktree.sh}
tick_seconds=${VLN_DISPATCH_TICK:-60}

usage() {
  cat >&2 <<'EOF'
usage: pool.sh enqueue <board.tsv>
       pool.sh slots <N>
       pool.sh outcome <VLN-NNNNN> <outcome> [detail...]
       pool.sh status
       pool.sh run [--once]
EOF
  exit 2
}

die() {
  echo "pool.sh: $*" >&2
  exit 2
}

now() {
  echo "${NOW:-$(date +%s)}"
}

# Replace a state file in one step, so a reader never sees half of it.
put() {
  local file=$1 tmp
  mkdir -p "$(dirname "$file")" || return 1
  tmp=$(mktemp "$file.XXXXXX") || return 1
  cat >"$tmp" && mv -f "$tmp" "$file"
}

pool_pid() {
  local pid
  pid=$(cat "$state/pool.pid" 2>/dev/null) || return 1
  case $pid in '' | *[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  echo "$pid"
}

cmd_slots() {
  [ $# -eq 1 ] || usage
  case $1 in '' | *[!0-9]*) die "slots must be a number from 1 to 50: $1" ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 50 ] || die "slots must be a number from 1 to 50: $1"
  echo "$1" | put "$state/slots" || die "cannot write $state/slots"
  echo "slots $1"
}

cmd_outcome() {
  [ $# -ge 2 ] || usage
  local key=$1 outcome=$2
  shift 2
  [[ $key =~ ^VLN-[0-9]+$ ]] || die "bad key: $key"
  case " $outcomes " in *" $outcome "*) ;; *) die "unknown outcome: $outcome" ;; esac
  write_outcome "$key" "$outcome" "$*" || die "cannot write $state/outcomes/$key"
}

write_outcome() {
  printf 'outcome=%s\nat=%s\ndetail=%s\n' "$2" "$(now)" "$3" | put "$state/outcomes/$1"
}

# The value of a `name=value` line in a state file.
field() {
  sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

# Print the first problem with a board as "line N: reason"; exit 1 if any.
validate_board() {
  awk -F'\t' -v header="$header" '
    function bad(m) { print "line " NR ": " m; failed = 1; exit 1 }
    index($0, "\r") { bad("carriage return") }
    NR == 1 { if ($0 != header) bad("bad header"); next }
    $0 == "" { next }
    NF != 7 { bad("expected 7 fields, got " NF) }
    $1 !~ /^VLN-[0-9]+$/ { bad("bad key: " $1) }
    $2 !~ /^(queue|adopt|manual|skip)$/ { bad("unknown kind: " $2) }
    ($2 == "queue" || $2 == "adopt") && ($3 == "" || $4 == "" || $5 == "") {
      bad("queue and adopt rows need repo, checkout and default_branch")
    }
    $3 != "" && $3 !~ /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/ { bad("bad repo: " $3) }
    $4 != "" && $4 !~ /^\// { bad("checkout must be an absolute path: " $4) }
    $6 != "" && $6 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ { bad("bad due date: " $6) }
    seen[$1]++ { bad("duplicate key: " $1) }
    END { if (!failed && NR == 0) { print "line 1: empty board"; exit 1 } }
  ' "$1"
}

# Whether <checkout> has a worktree on branch <branch>.
has_worktree() {
  grep -qx "branch refs/heads/$2" < <(git -C "$1" worktree list --porcelain 2>/dev/null)
}

# The branch fix-vuln uses for a ticket: the key, lowercased.
branch_of() {
  echo "$1" | tr '[:upper:]' '[:lower:]'
}

cmd_enqueue() {
  [ $# -eq 1 ] || usage
  local file=$1 problem key checkout stamp
  [ -f "$file" ] || die "no such board: $file"
  if ! problem=$(validate_board "$file"); then
    echo "enqueue: $problem" >&2
    exit 2
  fi
  # A queue row means Claude found no worktree and no PR for the ticket, so an
  # earlier run of it has ended: move its records aside so it can start again.
  # A worktree that exists after all (started since Claude looked) wins.
  stamp=$(now)
  while IFS=$'\t' read -r key checkout; do
    [ -e "$state/started/$key" ] || [ -e "$state/outcomes/$key" ] || continue
    has_worktree "$checkout" "$(branch_of "$key")" && continue
    mkdir -p "$state/history" || die "cannot write $state/history"
    [ -e "$state/started/$key" ] && mv -f "$state/started/$key" "$state/history/$key.$stamp.started"
    [ -e "$state/outcomes/$key" ] && mv -f "$state/outcomes/$key" "$state/history/$key.$stamp.outcome"
  done < <(awk -F'\t' 'NR > 1 && $2 == "queue" { print $1 "\t" $4 }' "$file")
  put "$state/board.tsv" <"$file" || die "cannot write $state/board.tsv"
}

cmd_status() {
  [ $# -eq 0 ] || usage
  local pid
  if [ -f "$state/view.txt" ]; then cat "$state/view.txt"; else echo 'no view yet'; fi
  if pid=$(pool_pid); then
    echo "pool running (pid $pid)"
  else
    echo 'pool not running'
    exit 3
  fi
}

# --- One tick -----------------------------------------------------------------
#
# Every file a tick builds lives in $tmp until the end, when tick.tsv (one row
# per started or ended ticket: key, state, holds-a-slot, detail), next.tsv
# (queue rows still waiting: key, repo, due, the ticket keeping the repo
# busy), leftovers and tick.meta replace the old ones.

# The previous tick's row for a key, to fall back on when a call fails.
previous_row() {
  awk -F'\t' -v k="$1" '$1 == k { print; exit }' "$state/tick.tsv" 2>/dev/null
}

emit() {
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >>"$tmp/tick"
}

mark_stale() {
  : >"$tmp/stale"
}

# A checkout's `git worktree list --porcelain`, once per tick.
worktrees_of() {
  local cache
  cache=$tmp/wt.$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')
  [ -f "$cache" ] || git -C "$1" worktree list --porcelain >"$cache" 2>/dev/null || : >"$cache"
  cat "$cache"
}

# The path of <checkout>'s worktree on <branch>, if it has one.
worktree_path() {
  worktrees_of "$1" | awk -v b="refs/heads/$2" '/^worktree / { p = substr($0, 10) } /^branch / && substr($0, 8) == b { print p; exit }'
}

# The ticket's PR on its branch: OPEN <url>, MERGED <url>, CLOSED <url>, NONE,
# or FAIL when gh couldn't say.
pr_state() {
  local out
  out=$("$gh" pr list --repo "$1" --head "$2" --state all --json state,url --limit 20 2>/dev/null) || {
    echo FAIL
    return
  }
  jq -r '
    (map(select(.state == "OPEN")) | first) as $open
    | (map(select(.state == "MERGED")) | first) as $merged
    | if $open then "OPEN \($open.url)"
      elif $merged then "MERGED \($merged.url)"
      elif length > 0 then "CLOSED \(.[0].url)"
      else "NONE" end' <<<"$out" 2>/dev/null || echo FAIL
}

# What the claude in a ticket's workspace is doing: waiting (on Ian: a dialog,
# or a STATUS.md in State: blocked), working, idle, noagent (a workspace with
# no claude), none (no workspace), or FAIL when herdr couldn't say.
worker_status() {
  [ -e "$tmp/herdr-failed" ] && {
    echo FAIL
    return
  }
  jq -r --arg p "$1" --arg k "$2" --slurpfile ws "$tmp/workspaces" '
    [$ws[0].result.workspaces[]
      | select(($p != "" and (.worktree.checkout_path // "") == $p) or .label == $k) | .workspace_id] as $ids
    | [.result.agents[] | select(.agent == "claude") | select(.workspace_id as $w | $ids | any(. == $w))
        | if .agent_status == "blocked"
             or ((.agent_status == "idle" or .agent_status == "done")
                 and ((.state_labels[.agent_status] // "") | startswith("blocked:"))) then "waiting"
          elif .agent_status == "working" then "working"
          else "idle" end] as $c
    | if ($c | length) == 0 then (if ($ids | length) > 0 then "noagent" else "none" end)
      elif ($c | any(. == "waiting")) then "waiting"
      elif ($c | any(. == "working")) then "working"
      else "idle" end' "$tmp/agents" 2>/dev/null || echo FAIL
}

# Fall back on the previous tick's row, if there is one. Returns 1 if not.
reuse_previous() {
  local prev
  mark_stale
  prev=$(previous_row "$1")
  [ -n "$prev" ] || return 1
  printf '%s\n' "$prev" >>"$tmp/tick"
}

# Work out one started or ended ticket's row.
classify() {
  local key=$1 started=$state/started/$1 repo checkout merged branch pr worker wt o slot
  repo=$(field "$started" repo)
  checkout=$(field "$started" checkout)
  merged=$(field "$started" merged_url)
  branch=$(branch_of "$key")

  if [ -f "$state/outcomes/$key" ]; then
    o=$(field "$state/outcomes/$key" outcome)
    slot=0
    # A worker that stopped with its PR still open leaves the PR to Ian, and
    # the repo stays busy so the next ticket can't conflict with it.
    if [ "$o" = stopped ] && [ -n "$repo" ] && [ -z "$merged" ]; then
      pr=$(pr_state "$repo" "$branch")
      case $pr in
        OPEN*) slot=1 ;;
        FAIL) reuse_previous "$key" && return ;;
      esac
    fi
    emit "$key" "$o" "$slot" "$(field "$state/outcomes/$key" detail)"
    return
  fi
  [ -f "$started" ] || return
  if [ -n "$merged" ]; then
    emit "$key" merged 0 "$merged"
    return
  fi

  pr=$(pr_state "$repo" "$branch")
  case $pr in
    FAIL) reuse_previous "$key" && return ;;
    MERGED*)
      printf 'merged_url=%s\n' "${pr#MERGED }" >>"$started"
      emit "$key" merged 0 "${pr#MERGED }"
      return
      ;;
  esac
  wt=$(worktree_path "$checkout" "$branch")
  worker=$(worker_status "$wt" "$key")
  if [ "$worker" = FAIL ]; then
    reuse_previous "$key" && return
    worker=none
  fi
  case $pr in
    OPEN*)
      if [ "$worker" = waiting ]; then emit "$key" pr-open-waiting 1 "${pr#OPEN }"; else emit "$key" pr-open 1 "${pr#OPEN }"; fi
      return
      ;;
    CLOSED*)
      emit "$key" pr-closed 1 "${pr#CLOSED }"
      return
      ;;
  esac
  case $worker in
    # Before there is a PR, a worker that has finished its turn is waiting on
    # Ian: it asked something, or it is planning with him.
    waiting | idle) emit "$key" waiting 1 '' ;;
    working) emit "$key" running 1 '' ;;
    *) if [ -n "$wt" ]; then emit "$key" stalled 1 "$wt"; else emit "$key" vanished 0 ''; fi ;;
  esac
}

# Track every adopt row: a worker someone else started, counted but never
# started by the pool.
adopt() {
  local key kind repo checkout
  while IFS=$'\t' read -r key kind repo checkout _; do
    [ "$kind" = adopt ] || continue
    [ -e "$state/started/$key" ] && continue
    printf 'repo=%s\ncheckout=%s\nstarted=%s\nadopted=1\n' "$repo" "$checkout" "$(now)" | put "$state/started/$key"
  done <"$tmp/board"
}

# Every key with a started or outcome record, in number order.
known_keys() {
  local f
  for f in "$state"/started/VLN-* "$state"/outcomes/VLN-*; do
    [ -e "$f" ] || continue
    f=${f##*/}
    [[ $f =~ ^VLN-[0-9]+$ ]] && echo "$f"
  done | sort -u -t- -k2,2n
}

# Repos kept busy by a worker the pool doesn't track: a worktree on a
# fix-vuln branch (exactly vln-<digits>) of an open ticket. One on a ticket
# that's no longer on the board is a leftover, listed for cleanup.
untracked_worktrees() {
  local checkout repo path branch key
  awk -F'\t' '($2 == "queue" || $2 == "adopt") && !seen[$4]++ { print $4 "\t" $3 }' "$tmp/board" |
    while IFS=$'\t' read -r checkout repo; do
      worktrees_of "$checkout" | awk '/^worktree / { p = substr($0, 10) } /^branch refs\/heads\/vln-[0-9]+$/ { print p "\t" substr($0, 19) }' |
        while IFS=$'\t' read -r path branch; do
          key=$(echo "$branch" | tr '[:lower:]' '[:upper:]')
          [ -e "$state/started/$key" ] && continue
          if awk -F'\t' -v k="$key" '$1 == k { found = 1 } END { exit !found }' "$tmp/board"; then
            printf '%s\t%s\n' "$repo" "$key" >>"$tmp/busy"
          else
            echo "$path" >>"$tmp/leftovers"
          fi
        done
    done
}

# Start a worker for a queue row. Returns 0 when started, 1 when the start
# failed for good (recorded as start-failed), 2 to try again next tick.
start_worker() {
  local key=$1 repo=$2 checkout=$3 default=$4 prompt out
  if [ ! -d "$checkout" ] || ! git -C "$checkout" rev-parse --git-dir >/dev/null 2>&1; then
    write_outcome "$key" start-failed "no checkout at $checkout"
    return 1
  fi
  if ! git -C "$checkout" fetch -q origin 2>/dev/null; then
    mark_stale
    return 2
  fi
  prompt=$state/prompts/$key.md
  cat <<EOF | put "$prompt" || return 2
Use the fix-vuln skill on $key (/fix-vuln $key).

This session was started by vln-dispatch's worker pool. Follow fix-vuln's "Pool workers" rule: record how your work on the ticket ends with
VLN_DISPATCH_STATE='$state' ~/.claude/skills/vln-dispatch/pool.sh outcome $key <outcome> [detail]
EOF
  if ! out=$(cd "$checkout" && BRANCH=$(branch_of "$key") LABEL=$key BASE=origin/$default PROMPT_FILE=$prompt NO_FOCUS=1 \
    "$add_worktree" </dev/null 2>&1); then
    write_outcome "$key" start-failed "$(printf '%s\n' "$out" | sed '/^[[:space:]]*$/d' | tail -n 1)"
    return 1
  fi
  printf 'repo=%s\ncheckout=%s\nstarted=%s\nadopted=0\n' "$repo" "$checkout" "$(now)" | put "$state/started/$key"
}

tick() {
  local slots used key kind repo checkout default due busy_key rc
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/vln-pool.XXXXXX") || return 1
  mkdir -p "$state/started" "$state/outcomes" "$state/prompts"
  : >"$tmp/tick"
  : >"$tmp/busy"
  : >"$tmp/leftovers"
  : >"$tmp/next"
  slots=$(cat "$state/slots" 2>/dev/null)
  case $slots in '' | *[!0-9]*) slots=4 ;; esac
  awk -F'\t' 'NR > 1 && $0 != ""' "$state/board.tsv" >"$tmp/board" 2>/dev/null || : >"$tmp/board"

  adopt
  if ! "$herdr" agent list >"$tmp/agents" 2>/dev/null || ! "$herdr" workspace list >"$tmp/workspaces" 2>/dev/null ||
    ! jq -e '.result.agents' "$tmp/agents" >/dev/null 2>&1 || ! jq -e '.result.workspaces' "$tmp/workspaces" >/dev/null 2>&1; then
    : >"$tmp/herdr-failed"
    mark_stale
  fi

  while read -r key <&3; do classify "$key"; done 3< <(known_keys)

  used=$(awk -F'\t' '$3 == 1' "$tmp/tick" | wc -l | tr -d ' ')
  awk -F'\t' '$3 == 1 { print $1 }' "$tmp/tick" | while read -r key; do
    printf '%s\t%s\n' "$(field "$state/started/$key" repo)" "$key" >>"$tmp/busy"
  done
  untracked_worktrees

  while IFS=$'\t' read -r key kind repo checkout default due _ <&3; do
    [ "$kind" = queue ] || continue
    [ -e "$state/started/$key" ] || [ -e "$state/outcomes/$key" ] && continue
    busy_key=$(awk -F'\t' -v r="$repo" '$1 == r { print $2; exit }' "$tmp/busy")
    if [ -n "$busy_key" ] || [ "$used" -ge "$slots" ]; then
      printf '%s\t%s\t%s\t%s\n' "$key" "$repo" "$due" "$busy_key" >>"$tmp/next"
      continue
    fi
    start_worker "$key" "$repo" "$checkout" "$default"
    rc=$?
    case $rc in
      0)
        used=$((used + 1))
        printf '%s\t%s\n' "$repo" "$key" >>"$tmp/busy"
        emit "$key" running 1 started
        ;;
      1) emit "$key" start-failed 0 "$(field "$state/outcomes/$key" detail)" ;;
      *) printf '%s\t%s\t%s\t\n' "$key" "$repo" "$due" >>"$tmp/next" ;;
    esac
  done 3<"$tmp/board"

  put "$state/tick.tsv" <"$tmp/tick"
  put "$state/next.tsv" <"$tmp/next"
  put "$state/leftovers" <"$tmp/leftovers"
  printf 'at=%s\nslots=%s\nused=%s\nstale=%s\n' "$(now)" "$slots" "$used" "$([ -e "$tmp/stale" ] && echo 1 || echo 0)" |
    put "$state/tick.meta"
  rm -rf "$tmp"
}

# --- The view -----------------------------------------------------------------

# How long ago an epoch time was: 45m, 7h, 3d.
age() {
  local d
  d=$(($(now) - $1))
  [ "$d" -ge 0 ] || d=0
  if [ "$d" -lt 3600 ]; then
    echo "$((d / 60))m"
  elif [ "$d" -lt 172800 ]; then
    echo "$((d / 3600))h"
  else
    echo "$((d / 86400))d"
  fi
}

# A ticket's repo, without its owner: from its started record, else the board.
repo_name() {
  local repo
  repo=$(field "$state/started/$1" repo)
  [ -n "$repo" ] || repo=$(awk -F'\t' -v k="$1" 'NR > 1 && $1 == k { print $3; exit }' "$state/board.tsv" 2>/dev/null)
  echo "${repo#*/}"
}

line() {
  printf '  %-10s %-26s %s\n' "$1" "$2" "$3"
}

# Print a section: its heading, at most <max> of the lines on stdin, then
# "+N more". Nothing at all when there are no lines.
section() {
  awk -v title="$1" -v max="$2" '
    NR == 1 { print title }
    NR <= max { print }
    END { if (NR > max) print "  +" NR - max " more" }'
}

render() {
  local slots used stale queued key st slot detail text started
  slots=$(field "$state/tick.meta" slots)
  used=$(field "$state/tick.meta" used)
  stale=$(field "$state/tick.meta" stale)
  queued=$(grep -c . "$state/next.tsv" 2>/dev/null)

  {
    printf 'VLN pool  slots %s/%s  queued %s  done %s  blocked %s  ended %s  %s' \
      "${used:-0}" "${slots:-?}" "${queued:-0}" \
      "$(awk -F'\t' '$2 == "done" || $2 == "awaiting-deployment"' "$state/tick.tsv" 2>/dev/null | wc -l | tr -d ' ')" \
      "$(awk -F'\t' '$2 == "blocked"' "$state/tick.tsv" 2>/dev/null | wc -l | tr -d ' ')" \
      "$(awk -F'\t' '$3 == 0 && $2 ~ /^(already-fixed|someone-else|oracle|wont-fix|stopped|start-failed|vanished)$/' "$state/tick.tsv" 2>/dev/null |
        wc -l | tr -d ' ')" \
      "$(date +%H:%M:%S)"
    [ "$stale" = 1 ] && printf '  STALE'
    echo

    while IFS=$'\t' read -r key st slot detail <&3; do
      case $st in
        running)
          started=$(field "$state/started/$key" started)
          text=running
          [ -n "$started" ] && text="running $(age "$started")"
          ;;
        waiting) text='waiting on you' ;;
        pr-open) text="PR open $detail" ;;
        pr-open-waiting) text="waiting on you, PR open $detail" ;;
        merged) text='merged, deploying' ;;
        # Stopped with its PR still open: handed back to Ian, and holding a
        # slot, so it shows here rather than under finished.
        stopped)
          [ "$slot" = 1 ] || continue
          text="waiting on you, stopped: $detail"
          ;;
        *) continue ;;
      esac
      line "$key" "$(repo_name "$key")" "$text"
    done 3<"$state/tick.tsv" | section 'in flight' 10

    while IFS=$'\t' read -r key _ _ detail <&3; do
      if [ -n "$detail" ]; then
        text="repo busy ($detail)"
      else
        text="due $(awk -F'\t' -v k="$key" 'NR > 1 && $1 == k { print $6; exit }' "$state/board.tsv")"
        [ "$text" = 'due ' ] && text='no due date'
      fi
      line "$key" "$(repo_name "$key")" "$text"
    done 3<"$state/next.tsv" | section 'next up' 10

    # Most recent first.
    while IFS=$'\t' read -r key st slot detail <&3; do
      case " $outcomes " in *" $st "*) ;; *) continue ;; esac
      [ "$st" = start-failed ] || [ "$slot" = 1 ] && continue
      printf '%s\t%s\n' "$(field "$state/outcomes/$key" at)" "$(line "$key" "$(repo_name "$key")" "$st${detail:+ $detail}")"
    done 3<"$state/tick.tsv" | sort -t$'\t' -k1,1nr | cut -f2- | section finished 8

    {
      while IFS=$'\t' read -r key st slot detail <&3; do
        case $st in
          stalled) text='stalled: worker gone (worktree left)' ;;
          vanished) text='ended without an outcome' ;;
          pr-closed) text="PR closed unmerged $detail" ;;
          start-failed) text="start failed: $detail" ;;
          *) continue ;;
        esac
        line "$key" "$(repo_name "$key")" "$text"
      done 3<"$state/tick.tsv"
      sed 's/^/  leftover worktree /' "$state/leftovers" 2>/dev/null
    } | section cleanup 10

    awk -F'\t' 'NR > 1 && ($2 == "manual" || $2 == "skip") { printf "  %-10s %s\n", $1, $7 }' "$state/board.tsv" 2>/dev/null |
      section 'by hand / skipped' 8
  } | put "$state/view.txt"
}

# --- The loop -----------------------------------------------------------------

sleeper=
release() {
  [ -n "$sleeper" ] && kill "$sleeper" 2>/dev/null
  [ -n "${tmp:-}" ] && rm -rf "$tmp"
  [ "$(cat "$state/pool.pid" 2>/dev/null)" = "$$" ] && rm -f "$state/pool.pid"
}

loop() {
  local pid
  if pid=$(pool_pid); then
    echo "pool already running (pid $pid)" >&2
    exit 1
  fi
  echo "$$" | put "$state/pool.pid" || die "cannot write $state/pool.pid"
  trap release EXIT
  trap 'exit 0' INT TERM HUP
  while :; do
    tick
    render
    [ -t 1 ] && printf '\033[H\033[2J'
    cat "$state/view.txt"
    # A background sleep, so a signal ends the wait at once.
    sleep "$tick_seconds" &
    sleeper=$!
    wait "$sleeper"
    sleeper=
  done
}

cmd_run() {
  case $# in
    0) loop ;;
    1) [ "$1" = --once ] || usage ;;
    *) usage ;;
  esac
  tick
  render
  cat "$state/view.txt"
}

main() {
  [ $# -ge 1 ] || usage
  local cmd=$1
  shift
  case $cmd in
    enqueue) cmd_enqueue "$@" ;;
    slots) cmd_slots "$@" ;;
    outcome) cmd_outcome "$@" ;;
    status) cmd_status "$@" ;;
    run) cmd_run "$@" ;;
    *) usage ;;
  esac
}

main "$@"
