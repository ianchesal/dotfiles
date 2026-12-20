# Forwarded SSH agent: one stable socket path for every pane
#
# A forwarded agent's socket (/tmp/ssh-XXXX/agent.NNN) changes on every login,
# but shells in a long-lived herdr or tmux session keep whichever one they
# started with. So in an SSH session, use ~/.ssh/agent-forwarded.sock instead:
# every pane, old or new, follows wherever that link points. Outside SSH
# sessions this does nothing.
#
# This file only adopts the link. It never repoints a live one, because the
# socket a pane inherits (herdr's herdr.sock.agent, say) can belong to a client
# that is attached but no longer in use. ~/.zshenv moves the link, on each new
# login and when the linked client disconnects; `ssh-agent-here` moves it by
# hand to the machine you're typing on.
#
# ~/.ssh/config's 1Password block and zshrc.d/1password.zsh both defer to a
# forwarded agent in an SSH session; `test -S` follows the symlink, so they keep
# working with the stable path. Skipped on work and gcw boxes, which keep their
# own ~/.ssh (the flag file and marker dir are tested directly).

if [[ -n "${SSH_CONNECTION:-}" && -n "${SSH_AUTH_SOCK:-}" ]] \
  && [[ ! -f "$HOME/.work_machine" && ! -d /etc/workstation-startup.d ]]; then
  _inherited_sock="$SSH_AUTH_SOCK"
  export SSH_AUTH_SOCK="$HOME/.ssh/agent-forwarded.sock"
  (( $+functions[_ssh_agent_heal] )) && _ssh_agent_heal
  # No forwarded agent to be found: keep what this shell came with
  [[ -S "$SSH_AUTH_SOCK" ]] || export SSH_AUTH_SOCK="$_inherited_sock"
  unset _inherited_sock
fi

if [[ "${SSH_AUTH_SOCK:-}" == "$HOME/.ssh/agent-forwarded.sock" ]] && (( $+functions[_ssh_agent_heal] )); then
  autoload -U add-zsh-hook
  add-zsh-hook precmd _ssh_agent_heal
fi
