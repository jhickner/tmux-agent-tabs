# Shared path helpers for tmux-agent-tabs.
# Sourced by scripts/* (not executed directly).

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
