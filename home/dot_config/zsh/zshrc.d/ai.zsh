# AI Shit

## Anthropic
CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR=true
# No "How is Claude doing?" surveys. Also set in the settings.json seed; this
# export reaches machines whose live settings.json predates that.
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1

## Pi
# Always emit OSC 52 on clipboard writes (drag-select in fullscreen mode, /copy,
# Ctrl+X). Inside herdr, SSH_CONNECTION and WT_SESSION are absent, so without
# this pi skips OSC 52 and select-to-copy never reaches the attached terminal.
# Also exported in dot_zprofile so herdr's server (and direct `agent start`
# panes) inherit it too.
export PI_CLIPBOARD_OSC52=1

# On a work machine (~/.work_machine), `claude` runs `claude-oracle` instead, so
# sessions go through the Oracle gateway without having to remember the name.
# claude-oracle is a function in the unmanaged ~/.zsh_local and itself calls
# `command claude`, so this cannot recurse. If it is missing on a work machine,
# refuse rather than silently fall back to the direct API. Everywhere else this
# is the plain binary; `claude-direct` (below) skips the gateway on purpose.
claude() {
  if [[ -f "${HOME}/.work_machine" ]]; then
    if (( ${+functions[claude-oracle]} || ${+commands[claude-oracle]} )); then
      claude-oracle "$@"
    else
      print -u2 'claude: work machine but no claude-oracle defined (check ~/.zsh_local); use `claude-direct` to bypass'
      return 1
    fi
  else
    command claude "$@"
  fi
}

# The plain binary against the direct API, never the Oracle gateway, on any
# machine. claude-oracle routes through `--settings ~/.claude/oracle-gateway.json`
# (whose env block sets ANTHROPIC_BASE_URL, ANTHROPIC_MODEL, ENABLE_TOOL_SEARCH)
# plus ANTHROPIC_CUSTOM_HEADERS, and claude exports all of those to its child
# processes. So `command claude` alone is not enough from a shell inside an
# Oracle session (a `!` command, a pane a claude spawned): it would inherit the
# gateway. Strip them in a subshell; auth is whatever /login or
# ANTHROPIC_API_KEY gives the plain binary.
claude-direct() {
  (
    unset ANTHROPIC_BASE_URL ANTHROPIC_MODEL ANTHROPIC_CUSTOM_HEADERS ENABLE_TOOL_SEARCH
    command claude "$@"
  )
}
