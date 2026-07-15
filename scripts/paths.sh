# Shared path helpers for tmux-agent-tabs.
# Sourced by scripts/* (not executed directly).

# tmux client wrapper. Optional AGENT_TABS_TMUX_L selects a non-default socket
# (used by the VHS demo so it never mutates the user's live server).
agent_tabs_tmux() {
    if [ -n "${AGENT_TABS_TMUX_L:-}" ]; then
        command tmux -L "$AGENT_TABS_TMUX_L" "$@"
    else
        command tmux "$@"
    fi
}

# Plugin-owned runtime state: caches, locks, Claude hook state, pi agent rows.
# Override with AGENT_TABS_STATE_DIR. Prefer the user's tmux config tree.
agent_tabs_state_dir() {
    if [ -n "${AGENT_TABS_STATE_DIR:-}" ]; then
        printf '%s' "$AGENT_TABS_STATE_DIR"
    elif [ -d "${HOME}/.config/tmux" ] || [ -f "${HOME}/.config/tmux/tmux.conf" ]; then
        printf '%s' "${HOME}/.config/tmux/tmux-agent-tabs"
    elif [ -d "${HOME}/.tmux" ]; then
        printf '%s' "${HOME}/.tmux/tmux-agent-tabs"
    else
        printf '%s' "${HOME}/.config/tmux/tmux-agent-tabs"
    fi
}

# Claude Code's own session registry (read-only input; not plugin state).
agent_tabs_claude_sessions() {
    printf '%s' "${HOME}/.claude/sessions"
}

# Cache/lock/bells, rewritten every second. Defaults to the state dir; set
# @agent_tabs_dir to move it off a cloud-synced config tree, where each tick
# would otherwise cost a sync round.
#
# Not TMPDIR: macOS dirhelper reaps /var/folders files untouched for 3 days, and
# the refresher lock's pid file is written once at claim — a session older than
# that would lose a live lock.
agent_tabs_runtime_dir() {
    if [ -n "${AGENT_TABS_RUNTIME_DIR:-}" ]; then
        printf '%s' "$AGENT_TABS_RUNTIME_DIR"
    else
        agent_tabs_state_dir
    fi
}

# Stable tmux session id for the current client (e.g. $0). Empty outside tmux.
# Prefer session_id over session_name: names can be renamed mid-flight.
agent_tabs_tmux_session_id() {
    agent_tabs_tmux display-message -p '#{session_id}' 2>/dev/null
}

# Per-tmux-session paths for tab-icon state. Optional $1 = session_id; default
# is the current client. Session ids contain '$' — always quote the result.
# All three live in the runtime dir: they are rewritten every tick, see
# agent_tabs_runtime_dir for why that must not be the config tree.
agent_tabs_cache_file() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}"
    [ -n "$sid" ] || return 1
    printf '%s/tabicons.cache.%s' "$(agent_tabs_runtime_dir)" "$sid"
}

agent_tabs_bells_file() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}"
    [ -n "$sid" ] || return 1
    printf '%s/tabicons.bells.%s' "$(agent_tabs_runtime_dir)" "$sid"
}

agent_tabs_refresher_lock() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}"
    [ -n "$sid" ] || return 1
    printf '%s/tabicons.refresher.%s' "$(agent_tabs_runtime_dir)" "$sid"
}
