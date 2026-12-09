#!/usr/bin/env bash
#
# Print the VLN ticket key fix-vuln should work on.
#
# Usage: ticket.sh [VLN-NNNNN | Jira URL]
#
# Accepts a key in any case, or a Jira link holding one (/browse/VLN-123, or a
# board or list link with selectedIssue=VLN-123). With no argument, or an empty
# one (what "$ARGUMENTS" gives a skill invoked bare), the key comes from the
# current git checkout: its toplevel directory's name if that is vln-<digits>,
# else the current branch if that is. Prints VLN-<digits> and exits 0; anything
# else prints usage and exits 2.

set -euo pipefail

usage() {
  echo 'usage: ticket.sh [VLN-NNNNN | Jira URL]' >&2
  exit 2
}

[ "$#" -le 1 ] || usage

bare_re='^vln-([0-9]+)$'
url_re='(/browse/|[?&]selectedissue=)vln-([0-9]+)([^a-z0-9-]|$)'

arg=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')

if [ -n "$arg" ]; then
  if [[ $arg =~ $bare_re ]]; then
    echo "VLN-${BASH_REMATCH[1]}"
  elif [[ $arg =~ $url_re ]]; then
    echo "VLN-${BASH_REMATCH[2]}"
  else
    usage
  fi
  exit 0
fi

top=$(git rev-parse --show-toplevel 2>/dev/null) || usage
for name in "$(basename "$top")" "$(git branch --show-current 2>/dev/null || true)"; do
  name=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
  if [[ $name =~ $bare_re ]]; then
    echo "VLN-${BASH_REMATCH[1]}"
    exit 0
  fi
done
usage
