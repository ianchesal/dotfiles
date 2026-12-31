#!/usr/bin/env bash
#
# Validate the repo's pi themes with pi's own schema and loader. Skipped when
# the managed pi installation or a compatible node runtime is unavailable.
#
# Run: script/tests/pi-theme.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$here/../..

if ! command -v node >/dev/null 2>&1 || ! command -v pi >/dev/null 2>&1; then
  echo 'pi-theme: skipped -- needs node and pi'
  exit 0
fi

version=$(pi --version 2>/dev/null)
module_dir=$HOME/.pi/agent/install/releases/$version/node_modules/@earendil-works/pi-coding-agent/dist/modes/interactive/theme
if [ ! -f "$module_dir/theme.js" ] || [ ! -f "$module_dir/theme-schema.js" ]; then
  echo "pi-theme: skipped -- managed pi $version theme modules not found"
  exit 0
fi

PI_THEME_MODULE_DIR=$module_dir \
PI_THEME_FILE=$repo/home/dot_pi/agent/themes/tokyonight-night.json \
  node --test --test-reporter=spec "$here/pi-theme.test.mjs"
