#!/usr/bin/env bash
#
# Tests for our pi extensions (home/dot_pi/agent/extensions: herdr-subagent, herdr-status),
# run with node's test runner against a fake herdr and pi. Needs a node that strips
# TypeScript types (22.18+/23.6+); on an older one the tests are skipped, not failed.
#
# Run: script/tests/pi-extensions.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

if ! command -v node >/dev/null 2>&1 || [ "$(node -p 'process.features.typescript || ""' 2>/dev/null)" = "" ]; then
  echo 'pi-extensions: skipped -- needs a node that strips TypeScript types'
  exit 0
fi

node --test --test-reporter=spec "$here/pi-extensions.test.ts"
