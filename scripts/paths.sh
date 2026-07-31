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

# Identity of the tmux *server*. Session ids are unique only within a server and
# restart at $0 in each new one, so keying state on the session id alone makes
# two servers share it. That fails silently and one-sidedly: the second server's
# refresher finds the lock held by a live *foreign* pid, correctly declines to
# steal it, and exits — leaving that server with no refresher at all, while its
# "is one alive?" check goes on seeing the other server's pid and never respawns.
# Its tabs just freeze. Shared caches are as bad: window ids collide across
# servers too, so the unread bit lands on whatever window holds that id here.
#
# socket_path cannot collide — two live servers cannot share a socket. Not the
# server pid, equally unique but new on every restart, which would orphan a set
# of files per restart forever; a reused socket path is harmless, since the cache
# is rewritten each tick and a dead-pid lock is already reclaimable.
#
# $TMUX is "<socket_path>,<server_pid>,<session_index>", so the hot path costs no
# fork. Ask the server only when $TMUX is unset (invoked outside tmux) or when
# AGENT_TABS_TMUX_L aims us at a socket $TMUX does not describe.
agent_tabs_server_key() {
    local sp
    if [ -n "${TMUX:-}" ] && [ -z "${AGENT_TABS_TMUX_L:-}" ]; then
        sp="${TMUX%%,*}"
    else
        sp=$(agent_tabs_tmux display-message -p '#{socket_path}' 2>/dev/null)
    fi
    [ -n "$sp" ] || return 1
    printf '%s' "${sp//\//_}"   # legible filename, and no fork to hash it
}

# Per-tmux-session paths for tab-icon state. Optional $1 = session_id; default
# is the current client. Keyed by server *and* session: the session id alone is
# not unique on a machine (see agent_tabs_server_key). Session ids contain '$' —
# always quote the result.
# The cache and bells live in the runtime dir: they are rewritten every tick,
# see agent_tabs_runtime_dir for why that must not be the config tree.
agent_tabs_cache_file() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}" key
    [ -n "$sid" ] || return 1
    key="$(agent_tabs_server_key)" || return 1
    printf '%s/tabicons.cache.%s.%s' "$(agent_tabs_runtime_dir)" "$key" "$sid"
}

# Sweep list: pids of the "sticky" command records (scripts/busy) whose window
# has just been visited, so the refresher can drop the files. Same keying as the
# cache — only the refresher owning that tmux session writes and reads it.
agent_tabs_sweep_file() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}" key
    [ -n "$sid" ] || return 1
    key="$(agent_tabs_server_key)" || return 1
    printf '%s/tabicons.sweep.%s.%s' "$(agent_tabs_runtime_dir)" "$key" "$sid"
}

agent_tabs_bells_file() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}" key
    [ -n "$sid" ] || return 1
    key="$(agent_tabs_server_key)" || return 1
    printf '%s/tabicons.bells.%s.%s' "$(agent_tabs_runtime_dir)" "$key" "$sid"
}

# The refresher singleton lock. Deliberately NOT in the runtime dir: that dir
# moves when @agent_tabs_dir changes, and a lock that moves is not a lock. A
# refresher spawned after the option changed looked for the lock in the new dir,
# found none, claimed it, and looped alongside the old one still holding the old
# dir's lock — two refreshers writing @agent_tab_icon a second, each with the
# TABICON_SPINNER it captured at spawn, so the marker flickered between styles.
# The pid file is written once at claim, not per tick, so the config tree costs
# nothing here (see agent_tabs_runtime_dir for why the caches can't live here).
agent_tabs_refresher_lock() {
    local sid="${1:-$(agent_tabs_tmux_session_id)}" key
    [ -n "$sid" ] || return 1
    key="$(agent_tabs_server_key)" || return 1
    printf '%s/tabicons.refresher.%s.%s' "$(agent_tabs_state_dir)" "$key" "$sid"
}
