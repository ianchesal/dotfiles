#!/usr/bin/env bash
#
# Tests for home/dot_claude/skills/fix-vuln/executable_ticket.sh. Runs it
# against real scratch git repos and worktrees, with and without an argument.
#
# Run: script/tests/fix-vuln-ticket.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject=$here/../../home/dot_claude/skills/fix-vuln/executable_ticket.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# macOS mktemp hands back /var/..., which git reports as /private/var/...
work=$(cd "$work" && pwd -P)
# Never let git find a repo above the scratch dir.
export GIT_CEILING_DIRECTORIES=$work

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

# new_repo <dir> <branch> -- a repo with one empty commit on <branch>.
new_repo() {
  git init -q -b "$2" "$1"
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
}

repo=$work/src/demo
new_repo "$repo" main
wt=$work/src/demo__worktrees/vln-14147
git -C "$repo" worktree add -q "$wt" -b vln-14147
mkdir -p "$wt/sub/dir"
other=$work/src/other
new_repo "$other" vln-321
nested=$work/vln-999/app
new_repo "$nested" main
plain=$work/plain
mkdir -p "$plain"

# expect <dir> <want-stdout> <want-exit> [args...]
expect() {
  local dir=$1 want_out=$2 want_code=$3 out code
  shift 3
  if out=$(cd "$dir" && "$subject" "$@" 2>"$work/err"); then code=0; else code=$?; fi
  check "in ${dir#"$work"/}: ${*:-<none>}" "$want_out|$want_code" "$out|$code"
}

echo "fix-vuln-ticket"

u=https://example.atlassian.net

# --- an explicit key or URL --------------------------------------------------
expect "$repo" VLN-14147 0 VLN-14147
expect "$repo" VLN-14147 0 vln-14147
expect "$repo" VLN-14147 0 "$u/browse/VLN-14147"
expect "$repo" VLN-14147 0 "$u/browse/vln-14147?focusedCommentId=5"
expect "$repo" VLN-14147 0 "$u/jira/software/c/projects/VLN/boards/12?selectedIssue=VLN-14147"
expect "$repo" VLN-14147 0 "$u/jira/software/c/projects/VLN/list?selectedIssue=VLN-14147&jql=x"

# --- no argument (or an empty one): the worktree's name, then the branch -----
expect "$wt" VLN-14147 0
expect "$wt" VLN-14147 0 ''
expect "$wt/sub/dir" VLN-14147 0
expect "$other" VLN-321 0
expect "$repo" '' 2
# Only the toplevel's own name counts, not a parent directory's.
expect "$nested" '' 2
expect "$plain" '' 2

# --- anything else is a usage error ------------------------------------------
expect "$repo" '' 2 SEC-12
expect "$repo" '' 2 "$u/browse/SEC-12"
expect "$repo" '' 2 VLN-12x
expect "$repo" '' 2 "$u/browse/VLN-12x"
expect "$repo" '' 2 VLN-
expect "$repo" '' 2 VLN-1 VLN-2
check "usage goes to stderr" "usage: ticket.sh [VLN-NNNNN | Jira URL]" "$(cat "$work/err")"

if [ "$failures" -gt 0 ]; then
  printf '  %d failure(s)\n' "$failures"
  exit 1
fi
