#!/usr/bin/env bash
#
# Tests for script/gen-pi-completions.py against a fake pi binary and a scratch
# ZDOTDIR -- never touches the real ~/.config/zsh/completions.
#
# Run: script/tests/gen-pi-completions.test.sh

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$here/../..
gen=$repo/script/gen-pi-completions.py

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

check_contains() {
  local label=$1 needle=$2 file=$3
  if grep -qF -- "$needle" "$file"; then
    printf '  ok   %s\n' "$label"
  else
    printf '  FAIL %s\n       missing: %s\n' "$label" "$needle"
    failures=$((failures + 1))
  fi
}

fake_pi=$work/fake-pi
cat >"$fake_pi" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  --version)
    echo '9.9.9'
    ;;
  --help)
    cat <<'HELP'
pi - fake pi

Commands:
  pi install <source> [-l]     Install extension source
  pi auth <command>            Manage provider credentials
  pi <command> --help          Show help

Options:
  --mode <mode>                  Output mode: text (default), json, or rpc
  --print, -p                    Non-interactive mode
  --session-dir <dir>            Directory for sessions
  --extension, -e <path>         Load an extension (can be used multiple times)
  --use-theme <name[/name]>      Set the initial theme
  --export <file> [output]       Export session to HTML
  --no-approve, -na              Ignore project-local files
  --                             End option parsing
  --help, -h                     Show this help
HELP
    ;;
  install)
    cat <<'HELP'
Usage:
  pi install <source>

Options:
  -l, --local       Install project-locally
  -na, --no-approve Ignore project-local files for this command
HELP
    ;;
  auth)
    cat <<'HELP'
Usage:
  pi auth login <provider>

Commands:
  login <provider>        Sign in with an account

Options for login:
  --no-browser            Do not open a browser, e.g. device code

Other options:
  --min-expiry <duration> Minimum lifetime, e.g. 30m or 1h
HELP
    ;;
esac
SH
chmod +x "$fake_pi"

zdotdir=$work/zsh
dest=$zdotdir/completions/_pi

echo 'gen-pi-completions'

PI_BIN=$fake_pi ZDOTDIR=$zdotdir "$gen" >/dev/null
check 'writes _pi to ZDOTDIR/completions/_pi' 'yes' "$([ -f "$dest" ] && echo yes || echo no)"
check_contains 'records pi version in header' 'from pi 9.9.9' "$dest"
check_contains 'extracts mode choices' ':mode:(text json rpc)' "$dest"
check_contains 'completes dir args with _files -/' ':dir:_files -/' "$dest"
check_contains 'marks repeatable flags with *' "'*'{-e,--extension}" "$dest"
check_contains 'keeps inner brackets in arg name' ':name[/name]:' "$dest"
check_contains 'supports two-arg --export' ':file:_files::output:_files' "$dest"
check_contains 'handles single-space subcommand option' "'(-na --no-approve)'{-na,--no-approve}'[Ignore project-local files for this command]'" "$dest"
check_contains 'does not truncate description on e.g.' 'Minimum lifetime, e.g. 30m or 1h' "$dest"
check_contains 'includes auth subcommand list' "'login:Sign in with an account'" "$dest"
check 'skips bare -- separator' 'no' "$(grep -qF "'--[" "$dest" && echo yes || echo no)"

if command -v zsh >/dev/null 2>&1; then
  check 'generated _pi passes zsh -f -n' '0' "$(zsh -f -n "$dest" >/dev/null 2>&1; echo $?)"
fi

printf '# sentinel\n' >"$dest"
PI_BIN=$fake_pi ZDOTDIR=$zdotdir "$gen" --if-missing >/dev/null
check '--if-missing leaves existing _pi untouched' '# sentinel' "$(cat "$dest")"

if [ "$failures" -gt 0 ]; then
  printf '%d failure(s)\n' "$failures" >&2
  exit 1
fi
