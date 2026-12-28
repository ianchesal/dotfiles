#!/usr/bin/env bash
#
# Tests for script/aws-config-default. It only filters stdin to stdout, so the
# real ~/.aws is never read or written.
#
# Run: script/tests/aws-config-default.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
merge() { "$here/../aws-config-default" /home/test; }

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

managed='[default]
region = us-east-1
credential_process = /home/test/bin/aws-1p "Personal AWS Console"'

echo 'aws-config-default'

check 'no live file yields just [default]' "$managed" "$(merge </dev/null)"

out=$(printf '[default]\nregion = eu-west-1\noutput = json\n[profile a]\nregion = us-west-2\n' | merge)
check 'a drifted [default] is replaced, the next profile kept' \
  "$managed"$'\n[profile a]\nregion = us-west-2' "$out"
check 'a merged file is unchanged' "$out" "$(merge <<<"$out")"

out=$(printf '# mine\n[profile a]\nregion = us-west-2\n\n[default]\nregion = x\n\n# about b\n[profile b]\nregion = y\n' | merge)
check 'order, blank lines and comments around [default] survive' \
  $'# mine\n[profile a]\nregion = us-west-2\n\n'"$managed"$'\n\n# about b\n[profile b]\nregion = y' "$out"

out=$(printf '[profile default-ish]\nregion = z\n' | merge)
check 'a file with no [default] gets one at the top' \
  "$managed"$'\n\n[profile default-ish]\nregion = z' "$out"
check 'and is then unchanged' "$out" "$(merge <<<"$out")"

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo 'all passed'
