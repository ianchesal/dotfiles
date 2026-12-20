#!/usr/bin/env bash
#
# Tests for the forwarded-agent link: home/dot_zshenv (a login claims the link,
# a dead link heals), zshrc.d/ssh-agent.zsh (panes adopt the link) and the
# ssh-agent-here function. Real ssh-agents on sockets in a scratch dir stand in
# for sshd's; HOME is scratch too, so the live link is never touched.
#
# Run: script/tests/ssh-agent-follow.test.sh

# The single-quoted programs below expand in the shells they are handed to.
# shellcheck disable=SC2016
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/../../home

# Short path: unix socket names are limited to ~104 bytes.
work=$(mktemp -d /tmp/saf.XXXXXX)
agents=()
cleanup() {
  local p
  for p in ${agents[@]+"${agents[@]}"}; do kill "$p" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT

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

export HOME=$work/home
export SSH_AGENT_SOCK_ROOT=$work/t
export SSH_CONNECTION='10.0.0.1 1000 10.0.0.9 22'
unset ZDOTDIR WSL_DISTRO_NAME WSL_INTEROP SSH_AUTH_SOCK
link=$HOME/.ssh/agent-forwarded.sock
mkdir -p "$HOME/.ssh" "$work/bin" "$work/t"
cp "$src/dot_zshenv" "$HOME/.zshenv"

# start_agent <socket>: a live agent; its pid lands in $agent_pid.
start_agent() {
  mkdir -p "$(dirname "$1")"
  agent_pid=$(ssh-agent -a "$1" | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')
  agents+=("$agent_pid")
}
target() { readlink "$link" || echo none; }
point() { ln -sfn "$1" "$link"; }

# login <name>: run a non-interactive zsh as sshd would, i.e. as a child of the
# process whose pid ends the socket name. Sets $login_sock and $agent_pid.
login() {
  mkdir -p "$work/t/ssh-$1"
  login_sock=$(bash -c '
    s=$1/agent.$$
    ssh-agent -a "$s" >"$1/env"
    SSH_AUTH_SOCK=$s zsh -c : >/dev/null 2>&1
    echo "$s"' bash "$work/t/ssh-$1")
  agent_pid=$(sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p' "$work/t/ssh-$1/env")
  agents+=("$agent_pid")
}

echo "login claims the link"
login mac; mac=$login_sock; mac_pid=$agent_pid
check "first login takes the link" "$mac" "$(target)"
login pc; pc=$login_sock; pc_pid=$agent_pid
check "later non-interactive login takes over while the first is live" "$pc" "$(target)"
SSH_AUTH_SOCK=$mac zsh -c ':'
check "a shell that only inherited a socket leaves the link alone" "$pc" "$(target)"
touch "$HOME/.work_machine"
login work
check "a work machine is left alone" "$pc" "$(target)"
rm "$HOME/.work_machine"
kill "$agent_pid"; rm -rf "$work/t/ssh-work"

echo "panes adopt the link"
herdr=$work/herdr.sock.agent
ln -s "$mac" "$herdr"
pane() { SSH_AUTH_SOCK=$1 zsh -c 'source "$1"; print -r -- "$SSH_AUTH_SOCK"' zsh "$src/dot_config/zsh/zshrc.d/ssh-agent.zsh"; }
check "herdr pane uses the fixed link" "$link" "$(pane "$herdr")"
check "herdr pane does not repoint it" "$pc" "$(target)"
check "pane with a dead inherited socket uses the link" "$link" "$(pane "$work/gone")"
check "no SSH session: socket untouched" "$mac" "$(SSH_CONNECTION='' pane "$mac")"

echo "heal"
kill "$pc_pid"; rm -f "$pc"
SSH_AUTH_SOCK=$link zsh -c ':'
check "falls back to the client still connected" "$mac" "$(target)"
kill "$mac_pid"; rm -f "$mac" "$link"
check "no live agent: pane keeps what it had" "$work/gone" "$(pane "$work/gone")"

echo "ssh-agent-here"
rm -rf "$work/t"/*
# Stand-ins for two sshd sessions: a process with a child whose environment
# carries SSH_CONNECTION, and an agent socket named after the parent's pid.
session() {
  local pid
  SSH_CONNECTION="$2" bash -c 'sleep 300 & wait' >/dev/null 2>&1 &
  pid=$!
  agents+=("$pid")
  until pgrep -P "$pid" >/dev/null; do sleep 0.05; done
  agents+=("$(pgrep -P "$pid")")
  start_agent "$work/t/ssh-$1/agent.$pid"
  session_sock=$work/t/ssh-$1/agent.$pid
}
session mac '10.0.0.1 1000 10.0.0.9 22'; mac=$session_sock
session pc '10.0.0.2 2000 10.0.0.9 22'; pc=$session_sock

cat >"$work/bin/ss" <<'FAKE'
#!/usr/bin/env bash
echo "0 0 10.0.0.9:22 10.0.0.1:1000 cubic lastsnd:1 lastrcv:$MAC_MS lastack:1"
echo "0 0 10.0.0.9:22 10.0.0.2:2000 cubic lastsnd:1 lastrcv:$PC_MS lastack:1"
FAKE
chmod +x "$work/bin/ss"
# here <mac ms> <pc ms> [args]; sets $rc, output in $work/out
run_here() {
  local m=$1 p=$2
  shift 2
  rc=0
  MAC_MS=$m PC_MS=$p PATH="$work/bin:$PATH" SSH_AUTH_SOCK=$link \
    zsh -f -c 'fpath=("$1" $fpath); autoload -Uz ssh-agent-here; shift; ssh-agent-here "$@"' \
    zsh "$src/dot_config/zsh/functions" "$@" >"$work/out" 2>&1 || rc=$?
}

point "$pc"
run_here 20 4000
check "moves to the machine just typed on" "0 $mac" "$rc $(target)"
check "says which machine" 1 "$(grep -c '10\.0\.0\.1' "$work/out")"
run_here 4000 20
check "and back" "0 $pc" "$rc $(target)"
run_here 20 60
check "two fresh connections: refuses, changes nothing" "1 $pc" "$rc $(target)"
run_here 5000 9000
check "nothing typed recently: refuses, changes nothing" "1 $pc" "$rc $(target)"
run_here 5000 20 10.0.0.1
check "an explicit address wins" "0 $mac" "$rc $(target)"
run_here 20 5000 10.9.9.9
check "unknown address: refuses, changes nothing" "1 $mac" "$rc $(target)"
run_here 20 5000 --list
check "--list shows both clients" 2 "$(grep -c '10\.0\.0\.' "$work/out")"
kill "$agent_pid"
run_here 5000 20
check "unresponsive agent: refuses, changes nothing" "1 $mac" "$rc $(target)"

echo
if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
