#!/usr/bin/env bash
#
# agent-tabs.tmux — TPM entrypoint for tmux-agent-tabs
# (tab icons, Claude/Codex/Grok usage, next-attention key).
#
# Install with the Tmux Plugin Manager (https://github.com/tmux-plugins/tpm):
#
#     set -g @plugin 'jhickner/tmux-agent-tabs'
#
# or, for local development, point it at a checkout:
#
#     set -g @plugin '/path/to/tmux-agent-tabs'
#
# Then drop the placeholders into your OWN format strings — the plugin only
# substitutes them in place, so whatever else you have around them is kept:
#
#     set -g window-status-format         ' #{agent_tab_icon}#{window_name} '
#     set -g window-status-current-format ' #{agent_tab_icon}#{window_name} #F '
#     set -g status-right                 '#{agent_usage} '
#
# #{agent_tab_icon} -> per-window session marker (spinner / ? / e / unread dot)
# #{agent_usage}    -> Claude/Codex/Grok usage percents (only for open sessions)
#
# The spinner and usage countdown need a ~1s refresh, so the plugin sets
# status-interval to 1 unless you opt out with:  set -g @agent_tabs_status_interval 'off'
#
# It also binds a key that jumps to the next window wanting attention (●/?/e):
#   set -g @agent_tabs_next_key    'M-a'   default; any tmux key, or 'off'
#   set -g @agent_tabs_next_prefix 'on'    require the prefix (default: no prefix)
#
# Marker colors (anything valid in #[fg=...]; empty = built-in default):
#   set -g @agent_tabs_color_working          '#3d8fd1'
#   set -g @agent_tabs_color_needs_permission '#c94922'
#   set -g @agent_tabs_color_errored          '#c94922'
#   set -g @agent_tabs_color_unread           '#ac9739'
#   set -g @agent_tabs_color_command          '#5f9e6e'   # scripts/busy runs
#
# Prefix any long command with scripts/busy to give it the same tab treatment as
# an agent turn (its own spinner, then the chime and the unread dot):
#   set -g @agent_tabs_command_spinner 'quad'   # claude|braille|quad|quad-heavy|dot|ascii
#
# Runtime dir for the once-a-second status cache (default: the state dir under
# your tmux config). Move it if that tree is cloud-synced — a ~/.config that
# symlinks into iCloud/Dropbox turns each tick into a sync round:
#   set -g @agent_tabs_dir '~/.agent-tabs'

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)"
# shellcheck source=scripts/paths.sh
. "$CURRENT_DIR/scripts/paths.sh"
# Prefer agent_tabs_tmux so AGENT_TABS_TMUX_L (demo socket) is honored and we
# never accidentally reconfigure the user's default server from a run-shell.
t() { agent_tabs_tmux "$@"; }

# Plain user options, not #() calls: a #() here is re-forked per window on every
# status redraw. Both are written once a second by scripts/tab-icon --refresh.
tab_icon="#{@agent_tab_icon}"
usage="#{@agent_usage}"

# --- placeholder interpolation (idiomatic TPM; cf. tmux-cpu) -----------------
# For each option, replace every placeholder with its #() call and write it
# back. Untouched if the option holds no placeholder, so this is safe to run
# against options the user never opted into.
placeholders=('#{agent_tab_icon}' '#{agent_usage}')
replacements=("$tab_icon" "$usage")

interpolate_option() {
    local opt="$1" orig value i
    orig="$(t show-option -gqv "$opt")"
    value="$orig"
    for ((i = 0; i < ${#placeholders[@]}; i++)); do
        value="${value//${placeholders[i]}/${replacements[i]}}"
    done
    # Only write back when a placeholder was actually present, so an option the
    # user never opted into is left completely untouched.
    [ "$value" != "$orig" ] && t set-option -gq "$opt" "$value"
}

for opt in status-left status-right \
           window-status-format window-status-current-format status-format[0] status-format[1]; do
    interpolate_option "$opt"
done

# --- refresh cadence ---------------------------------------------------------
if [ "$(t show-option -gqv @agent_tabs_status_interval)" != "off" ]; then
    t set-option -g status-interval 1
fi

# --- runtime dir -------------------------------------------------------------
# Exported into the tmux environment so scripts read it without a round-trip and
# spawned refreshers inherit it.
runtime_dir="$(t show-option -gqv @agent_tabs_dir)"
if [ -n "$runtime_dir" ]; then
    runtime_dir="${runtime_dir/#\~/$HOME}"          # tmux does not expand ~
    t set-environment -g AGENT_TABS_RUNTIME_DIR "$runtime_dir"
    export AGENT_TABS_RUNTIME_DIR="$runtime_dir"
    mkdir -p "$runtime_dir" 2>/dev/null
else
    t set-environment -gu AGENT_TABS_RUNTIME_DIR 2>/dev/null
fi

# --- refreshers (one per session) --------------------------------------------
# No reader forks at render time now, so nothing lazily spawns these. Spawns are
# singleton-guarded per session_id, so re-sourcing this file can't stack loops.
start_refresher() {
    ( "$CURRENT_DIR/scripts/tab-icon" --refresh "$1" >/dev/null 2>&1 </dev/null & )
}
while read -r sid; do
    [ -n "$sid" ] && start_refresher "$sid"
done < <(t list-sessions -F '#{session_id}' 2>/dev/null)

# client-attached is the self-heal path if a refresher ever dies. High hook index
# so we don't clobber the user's own hooks.
t set-hook -g session-created[99] \
    "run-shell -b \"$CURRENT_DIR/scripts/tab-icon --refresh '#{session_id}'\""
t set-hook -g client-attached[99] \
    "run-shell -b \"$CURRENT_DIR/scripts/tab-icon --refresh '#{session_id}'\""

# --- next-attention key ------------------------------------------------------
# Bind a key to next-dot, resolved to this checkout so no path is needed.
# Default M-a (no prefix); override the key with @agent_tabs_next_key ('off' to
# disable), or require the prefix with @agent_tabs_next_prefix 'on'.
next_key="$(t show-option -gqv @agent_tabs_next_key)"
[ -n "$next_key" ] || next_key='M-a'
if [ "$next_key" != "off" ]; then
    # '#{session_id}' is expanded by tmux against the client that pressed the
    # key. next-dot cannot work this out for itself: a display-message from
    # inside the script answers for the most recent client, so a second client
    # on a second session would jump the wrong one. Single-quoted — ids are like
    # $3 and tmux runs this through sh.
    if [ "$(t show-option -gqv @agent_tabs_next_prefix)" = "on" ]; then
        t bind-key    "$next_key" run-shell "$CURRENT_DIR/scripts/next-dot '#{session_id}'"
    else
        t bind-key -n "$next_key" run-shell "$CURRENT_DIR/scripts/next-dot '#{session_id}'"
    fi
fi

# --- usage click-to-jump -----------------------------------------------------
# Click a provider segment in the usage readout to jump to a window running that
# provider's session. scripts/usage wraps each segment in
# range=user|atu-<provider> (short prefix: tmux caps mouse_status_range at 15
# chars); MouseDown1Status hands the clicked range to scripts/jump and falls
# back to tmux's default window-select (-t=) for any other status click, so
# clicking window tabs still works. Disable with:
#   set -g @agent_tabs_usage_click 'off'
if [ "$(t show-option -gqv @agent_tabs_usage_click)" != "off" ]; then
    t bind-key -n MouseDown1Status if-shell -F \
        '#{m:atu-*,#{mouse_status_range}}' \
        "run-shell -b \"$CURRENT_DIR/scripts/jump '#{mouse_status_range}' '#{session_id}'\"" \
        "select-window -t="
fi
