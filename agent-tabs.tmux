#!/usr/bin/env bash
#
# agent-tabs.tmux — TPM entrypoint for tmux-agent-tabs
# (tab icons, Claude/Grok usage, next-attention key).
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
# #{agent_usage}    -> Claude/Grok usage percents (only for open sessions)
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

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)"

# The #() shell calls the placeholders expand to. #{window_id} inside the
# tab-icon call is left for tmux to expand per-window at render time.
tab_icon="#($CURRENT_DIR/scripts/tab-icon #{window_id})"
usage="#($CURRENT_DIR/scripts/usage)"

# --- placeholder interpolation (idiomatic TPM; cf. tmux-cpu) -----------------
# For each option, replace every placeholder with its #() call and write it
# back. Untouched if the option holds no placeholder, so this is safe to run
# against options the user never opted into.
placeholders=('#{agent_tab_icon}' '#{agent_usage}')
replacements=("$tab_icon" "$usage")

interpolate_option() {
    local opt="$1" orig value i
    orig="$(tmux show-option -gqv "$opt")"
    value="$orig"
    for ((i = 0; i < ${#placeholders[@]}; i++)); do
        value="${value//${placeholders[i]}/${replacements[i]}}"
    done
    # Only write back when a placeholder was actually present, so an option the
    # user never opted into is left completely untouched.
    [ "$value" != "$orig" ] && tmux set-option -gq "$opt" "$value"
}

for opt in status-left status-right \
           window-status-format window-status-current-format; do
    interpolate_option "$opt"
done

# --- refresh cadence ---------------------------------------------------------
if [ "$(tmux show-option -gqv @agent_tabs_status_interval)" != "off" ]; then
    tmux set-option -g status-interval 1
fi

# --- next-attention key ------------------------------------------------------
# Bind a key to next-dot, resolved to this checkout so no path is needed.
# Default M-a (no prefix); override the key with @agent_tabs_next_key ('off' to
# disable), or require the prefix with @agent_tabs_next_prefix 'on'.
next_key="$(tmux show-option -gqv @agent_tabs_next_key)"
[ -n "$next_key" ] || next_key='M-a'
if [ "$next_key" != "off" ]; then
    if [ "$(tmux show-option -gqv @agent_tabs_next_prefix)" = "on" ]; then
        tmux bind-key    "$next_key" run-shell "$CURRENT_DIR/scripts/next-dot"
    else
        tmux bind-key -n "$next_key" run-shell "$CURRENT_DIR/scripts/next-dot"
    fi
fi
