#!/usr/bin/env bash
#
# Tests for `just claude::install-plugins`, run against a fake claude and a
# scratch plugin list, so no real plugin is touched.
#
# Run: script/tests/claude-install-plugins.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$here/../..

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

# The recipe reads $REPO/claude/plugins and REPO is the justfile's directory, so
# give it a scratch repo holding just the module under test.
mkdir -p "$work/repo/claude" "$work/bin"
cp "$repo/just/claude.just" "$work/repo/claude.just"
cat >"$work/repo/justfile" <<'JUST'
export REPO := justfile_directory()
mod claude 'claude.just'
JUST
cat >"$work/repo/claude/plugins" <<'LIST'
# a comment

one@known acme/known
two@new acme/new
three@new acme/new
LIST

# Records mutating calls, and drains stdin to prove the list survives it.
cat >"$work/bin/claude" <<'FAKE'
#!/usr/bin/env bash
cat >/dev/null
case "$*" in
  'plugin list --json') echo "$FAKE_INSTALLED" ;;
  'plugin marketplace list --json') echo '[{"name":"known"}]' ;;
  *)
    echo "$*" >>"$CLAUDE_CALLS"
    [ -z "${FAKE_FAIL:-}" ] || [[ "$*" != *"$FAKE_FAIL"* ]]
    ;;
esac
FAKE
chmod +x "$work/bin/claude"

run() {
  : >"$work/calls"
  rc=0
  env PATH="$work/bin:$PATH" CLAUDE_CALLS="$work/calls" FAKE_INSTALLED="$1" FAKE_FAIL="${2:-}" \
    just --justfile "$work/repo/justfile" claude::install-plugins >/dev/null 2>&1 || rc=$?
}

all='plugin install --scope user one@known
plugin marketplace add acme/new
plugin install --scope user two@new
plugin install --scope user three@new'

echo 'claude::install-plugins'

run '[]'
check 'nothing installed: adds the missing marketplace once, installs all' "$all" "$(cat "$work/calls")"
check 'nothing installed: succeeds' 0 "$rc"

run '[{"id":"one@known","scope":"user","enabled":false},{"id":"two@new","scope":"user"},{"id":"three@new","scope":"user"}]'
check 'all installed, one disabled: changes nothing' '' "$(cat "$work/calls")"
check 'all installed: succeeds' 0 "$rc"

run '[{"id":"one@known","scope":"project"},{"id":"two@new","scope":"user"},{"id":"three@new","scope":"user"}]'
check 'project-scoped install does not count' 'plugin install --scope user one@known' "$(cat "$work/calls")"

run '[]' 'install --scope user one@known'
check 'a failed install does not stop the rest' "$all" "$(cat "$work/calls")"
check 'a failed install is reported' 1 "$rc"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
