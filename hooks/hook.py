#!/usr/bin/env python3
"""Claude Code lifecycle hook for tmux-agent-tabs.

Registered globally in ~/.claude/settings.json for SessionStart, Notification,
Stop, StopFailure and SessionEnd. Reads the hook event JSON from stdin and writes
a small per-session state file that tab-icon joins to Claude's session registry.

Design constraints:
- Runs on Claude's hot path (every turn end fires Stop), so: stdlib only, no
  network, fast, and ALWAYS exit 0. Exiting 2 on a Stop hook would force Claude to
  keep responding, so we never do that.
- The sessions registry (~/.claude/sessions/*.json) is the roster of *which*
  instances exist; this file only records the nuance the registry can't express
  (needs-permission vs finished vs errored) plus the tmux pane to jump to.
"""

import json
import os
import sys
import time


def state_root():
    """Plugin state root — mirrors scripts/paths.sh agent_tabs_state_dir()."""
    env = os.environ.get("AGENT_TABS_STATE_DIR")
    if env:
        return env
    home = os.path.expanduser("~")
    cfg = os.path.join(home, ".config", "tmux")
    if os.path.isdir(cfg) or os.path.isfile(os.path.join(cfg, "tmux.conf")):
        return os.path.join(cfg, "tmux-agent-tabs")
    legacy = os.path.join(home, ".tmux")
    if os.path.isdir(legacy):
        return os.path.join(legacy, "tmux-agent-tabs")
    return os.path.join(cfg, "tmux-agent-tabs")


STATE_DIR = os.path.join(state_root(), "state")


def derive_status(evt):
    """Map a hook event to one of our display statuses."""
    name = evt.get("hook_event_name", "")
    if name == "Notification":
        # notification_type disambiguates "waiting on you" from "blocked on you".
        # Any Notification is Claude asking for your attention — a waiting state,
        # never active work — so an unknown type falls back to "finished"
        # (waiting on you), not "working".
        return {
            "permission_prompt": "needs-permission",
            "idle_prompt": "finished",
        }.get(evt.get("notification_type", ""), "finished")
    if name == "StopFailure":
        return "errored"
    if name == "Stop":
        return "finished"
    if name == "SessionStart":
        return "working"
    return "working"


def main():
    # A wrapper driving the CLI headlessly reports the tab itself and owns the
    # row (see the agents/ records tab-icon reads). Ours would be a second row
    # for the same window, and a worse one: interrupting a turn through the SDK
    # fires no Stop, so it would sit on "working" for as long as the wrapper
    # lives. The wrapper is responsible for clearing any record we left behind
    # for a session id it later resumes.
    if os.environ.get("AGENT_TABS_WRAPPED"):
        return

    try:
        evt = json.load(sys.stdin)
    except Exception:
        # Malformed/empty stdin: nothing to record, but never break the turn.
        return

    session_id = evt.get("session_id")
    if not session_id:
        return

    os.makedirs(STATE_DIR, exist_ok=True)
    path = os.path.join(STATE_DIR, f"{session_id}.json")

    # SessionEnd: the session is gone — drop its tile so the row vanishes.
    if evt.get("hook_event_name") == "SessionEnd":
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
        return

    # Preserve fields that only arrive on some events (tmux_pane at SessionStart,
    # model/title from SessionStart) across later Stop/Notification events.
    prior = {}
    try:
        with open(path) as f:
            prior = json.load(f)
    except (FileNotFoundError, ValueError):
        pass

    message = (evt.get("message") or "").strip().replace("\n", " ")
    if len(message) > 120:
        message = message[:117] + "..."

    state = {
        "session_id": session_id,
        "cwd": evt.get("cwd") or prior.get("cwd"),
        "status": derive_status(evt),
        "last_event": evt.get("hook_event_name"),
        "message": message or prior.get("message", ""),
        # model/title only appear on SessionStart; keep whatever we last saw.
        "model": evt.get("model") or prior.get("model"),
        "session_title": evt.get("session_title") or prior.get("session_title"),
        # TMUX_PANE is inherited from the pane Claude launched in. Capture it once
        # (SessionStart) and keep it; fall back to any event if not yet recorded.
        "tmux_pane": os.environ.get("TMUX_PANE") or prior.get("tmux_pane"),
        "ts": time.time(),
    }

    # Atomic write so readers never see a half-written file (hooks from different
    # sessions can fire concurrently; same-session collisions are rare but this is
    # cheap insurance).
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, path)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # A tab-status hook must never disrupt Claude. Swallow everything, exit 0.
        pass
    sys.exit(0)
