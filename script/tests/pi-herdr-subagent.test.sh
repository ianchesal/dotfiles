#!/usr/bin/env bash
#
# Tests for the herdr-subagent pi extension (home/dot_pi/agent/extensions/herdr-subagent),
# run with node's test runner against a fake herdr and pi. Needs a node that strips
# TypeScript types (22.18+/23.6+); on an older one the tests are skipped, not failed.
#
# Run: script/tests/pi-herdr-subagent.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

if ! command -v node >/dev/null 2>&1 || [ "$(node -p 'process.features.typescript || ""' 2>/dev/null)" = "" ]; then
  echo 'pi-herdr-subagent: skipped -- needs a node that strips TypeScript types'
  exit 0
fi

node --test --test-reporter=spec "$here/pi-herdr-subagent.test.ts"
