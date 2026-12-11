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
  printf 'outcome=%s\nat=%s\ndetail=%s\n' "$outcome" "$(now)" "$*" | put "$state/outcomes/$key" ||
    die "cannot write $state/outcomes/$key"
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

main() {
  [ $# -ge 1 ] || usage
  local cmd=$1
  shift
  case $cmd in
    enqueue) cmd_enqueue "$@" ;;
    slots) cmd_slots "$@" ;;
    outcome) cmd_outcome "$@" ;;
    status) cmd_status "$@" ;;
    *) usage ;;
  esac
}

main "$@"
