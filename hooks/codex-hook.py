#!/usr/bin/env python3
"""Codex lifecycle recorder for tmux-agent-tabs.

Install for SessionStart, UserPromptSubmit, PermissionRequest, PostToolUse,
Stop, and SessionEnd.  The hook is deliberately stdlib-only and best-effort:
it must never interrupt a Codex turn.
"""

import json
import os
import subprocess
import sys
import time
from pathlib import Path


def state_root():
    env = os.environ.get("AGENT_TABS_STATE_DIR")
    if env:
        return Path(env)
    home = Path.home()
    cfg = home / ".config" / "tmux"
    if cfg.is_dir() or (cfg / "tmux.conf").is_file():
        return cfg / "tmux-agent-tabs"
    legacy = home / ".tmux"
    if legacy.is_dir():
        return legacy / "tmux-agent-tabs"
    return cfg / "tmux-agent-tabs"


STATE_DIR = state_root() / "agents"


def safe_id(value):
    """Keep a session id within one filename even if a future id is not a UUID."""
    return "".join(c if c.isalnum() or c in "._-" else "_" for c in value)


def codex_pid():
    """Find the long-lived Codex ancestor above the hook's intermediary shell."""
    pid = os.getppid()
    fallback = pid
    for _ in range(12):
        try:
            row = subprocess.run(
                ["ps", "-o", "ppid=", "-o", "comm=", "-p", str(pid)],
                check=False,
                capture_output=True,
                text=True,
                timeout=1,
            ).stdout.strip()
            if not row:
                break
            parent, command = row.split(None, 1)
            name = os.path.basename(command).lower()
            if name == "codex" or name.startswith("codex-"):
                return pid
            pid = int(parent)
            if pid <= 1:
                break
        except (OSError, ValueError, subprocess.SubprocessError):
            break
    # Command hooks normally inherit the foreground Codex process group. This
    # is a better fallback than the short-lived intermediary shell when ps is
    # unavailable, but avoid returning our own process group in test runners.
    try:
        group = os.getpgrp()
        if group > 1 and group != os.getpid():
            return group
    except OSError:
        pass
    return fallback


def latest_primary_limit(transcript):
    """Read the newest Codex token_count rate limit from a bounded log tail."""
    if not transcript:
        return None
    try:
        with open(transcript, "rb") as handle:
            handle.seek(0, os.SEEK_END)
            end = handle.tell()
            handle.seek(max(0, end - 512 * 1024))
            data = handle.read().decode("utf-8", "replace")
        for line in reversed(data.splitlines()):
            if '"token_count"' not in line or '"rate_limits"' not in line:
                continue
            item = json.loads(line)
            payload = item.get("payload") or {}
            limits = payload.get("rate_limits") or {}
            primary = limits.get("primary") or {}
            used = primary.get("used_percent")
            reset = primary.get("resets_at")
            window = primary.get("window_minutes")
            if isinstance(used, (int, float)):
                return {
                    "usage_percent": max(0, min(100, int(used + 0.5))),
                    "usage_resets_at": int(reset) if isinstance(reset, (int, float)) else 0,
                    "usage_window_minutes": int(window) if isinstance(window, (int, float)) else 0,
                    "usage_ts": time.time(),
                }
    except (OSError, ValueError, TypeError):
        pass
    return None


def derive_status(event, prior):
    event_name = event.get("hook_event_name", "")
    if event_name == "SessionStart" and event.get("source") == "compact":
        return prior.get("status") or "working"
    return {
        "SessionStart": "finished",
        "UserPromptSubmit": "working",
        "PermissionRequest": "needs-permission",
        "PostToolUse": "working",
        "Stop": "finished",
    }.get(event_name, "finished")


def main():
    try:
        event = json.load(sys.stdin)
    except Exception:
        return

    session_id = event.get("session_id") or os.environ.get("CODEX_THREAD_ID")
    if not session_id:
        return

    path = STATE_DIR / f"codex-{safe_id(str(session_id))}.json"
    if event.get("hook_event_name") == "SessionEnd":
        try:
            path.unlink()
        except FileNotFoundError:
            pass
        return

    prior = {}
    try:
        prior = json.loads(path.read_text())
    except (OSError, ValueError):
        pass

    transcript = event.get("transcript_path") or prior.get("transcript_path") or ""
    state = {
        "agent": "codex",
        "session_id": session_id,
        "pid": codex_pid(),
        "cwd": event.get("cwd") or prior.get("cwd") or os.getcwd(),
        "name": "",
        "model": event.get("model") or prior.get("model") or "",
        "status": derive_status(event, prior),
        "last_event": event.get("hook_event_name", ""),
        "transcript_path": transcript,
        "tmux_pane": os.environ.get("TMUX_PANE") or prior.get("tmux_pane") or "",
        "ts": time.time(),
    }
    state["name"] = os.path.basename(state["cwd"].rstrip(os.sep)) or "~"
    for key in ("usage_percent", "usage_resets_at", "usage_window_minutes", "usage_ts"):
        if key in prior:
            state[key] = prior[key]
    current_limit = latest_primary_limit(transcript)
    if current_limit:
        state.update(current_limit)

    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(f"{path.name}.{os.getpid()}.tmp")
        tmp.write_text(json.dumps(state, separators=(",", ":")))
        os.replace(tmp, path)
    except OSError:
        pass


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)
