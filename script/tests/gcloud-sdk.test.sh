#!/usr/bin/env bash
#
# Tests for script/gcloud-sdk. Builds a fake SDK archive whose install.sh records
# its arguments, serves it through a file:// download base, and installs into a
# scratch dir, so nothing touches a real SDK or the network.
#
# Run: script/tests/gcloud-sdk.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject=$here/../gcloud-sdk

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

# A fake archive per platform name, with an install.sh that records its args.
mkdir -p "$work/dl" "$work/build/google-cloud-sdk/bin"
cat >"$work/build/google-cloud-sdk/install.sh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >"$(dirname "$0")/install-args"
FAKE
chmod +x "$work/build/google-cloud-sdk/install.sh"
printf '#!/bin/sh\n' >"$work/build/google-cloud-sdk/bin/gcloud"
tar -czf "$work/dl/google-cloud-cli-darwin-arm.tar.gz" -C "$work/build" google-cloud-sdk

run() {
  GCLOUD_DOWNLOAD_BASE="file://$work/dl" GCLOUD_UNAME_S=Darwin GCLOUD_UNAME_M=arm64 \
    CLOUDSDK_CONFIG="$work/config" "$subject" "$@" </dev/null 2>&1
}

echo 'gcloud-sdk platform'
plat() { GCLOUD_UNAME_S=$1 GCLOUD_UNAME_M=$2 "$subject" platform 2>&1 || true; }
check 'macOS arm64' darwin-arm "$(plat Darwin arm64)"
check 'macOS x86_64' darwin-x86_64 "$(plat Darwin x86_64)"
check 'Linux x86_64' linux-x86_64 "$(plat Linux x86_64)"
check 'Linux aarch64 maps to linux-arm' linux-arm "$(plat Linux aarch64)"
check 'unknown arch is refused' 1 "$(plat Linux riscv64 | grep -c 'Unsupported architecture')"

echo 'gcloud-sdk install'
sdk=$work/home/google-cloud-sdk
GCLOUD_SDK_DIR=$sdk run install >/dev/null
check 'extracts into GCLOUD_SDK_DIR' yes "$([ -f "$sdk/bin/gcloud" ] && echo yes || echo no)"
check 'runs install.sh without rc edits' \
  '--quiet --path-update=false --command-completion=false --usage-reporting=false' "$(cat "$sdk/install-args")"
out=$(GCLOUD_SDK_DIR=$sdk run install)
check 'second install is a no-op' 1 "$(grep -c 'already installed' <<<"$out")"

missing=$work/home2/google-cloud-sdk
GCLOUD_UNAME_M=x86_64 GCLOUD_SDK_DIR=$missing GCLOUD_DOWNLOAD_BASE="file://$work/dl" \
  GCLOUD_UNAME_S=Darwin "$subject" install >/dev/null 2>&1 && rc=0 || rc=$?
check 'failed download exits non-zero' 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check 'failed download leaves no SDK dir' no "$([ -e "$missing" ] && echo yes || echo no)"

echo 'gcloud-sdk uninstall'
out=$(GCLOUD_SDK_DIR=$sdk run uninstall || true)
check 'refuses without a terminal or FORCE' 1 "$(grep -c 'without a terminal' <<<"$out")"
check 'SDK still present after refusal' yes "$([ -d "$sdk" ] && echo yes || echo no)"

mkdir -p "$work/notsdk/keep"
out=$(FORCE=1 GCLOUD_SDK_DIR=$work/notsdk run uninstall || true)
check 'refuses a dir that is not an SDK' 1 "$(grep -c 'does not look like a gcloud SDK' <<<"$out")"
check 'non-SDK dir untouched' yes "$([ -d "$work/notsdk/keep" ] && echo yes || echo no)"

mkdir -p "$work/config"
out=$(FORCE=1 GCLOUD_SDK_DIR=$sdk run uninstall)
check 'FORCE=1 removes the SDK' no "$([ -e "$sdk" ] && echo yes || echo no)"
check 'keeps the gcloud config dir' yes "$([ -d "$work/config" ] && echo yes || echo no)"
check 'says the config dir was kept' 1 "$(grep -c "Kept $work/config" <<<"$out")"
out=$(FORCE=1 GCLOUD_SDK_DIR=$sdk run uninstall)
check 'uninstall with nothing there is a no-op' 1 "$(grep -c 'Nothing to uninstall' <<<"$out")"

if [ "$failures" -ne 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
echo 'all passed'
