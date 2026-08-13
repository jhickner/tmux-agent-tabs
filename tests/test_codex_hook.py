#!/usr/bin/env python3
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
HOOK = ROOT / "hooks" / "codex-hook.py"
USAGE = ROOT / "scripts" / "usage"


class CodexIntegrationTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.state = self.root / "state"
        self.home = self.root / "home"
        self.home.mkdir()
        self.transcript = self.root / "rollout.jsonl"
        self.transcript.write_text(
            json.dumps({"type": "session_meta", "payload": {"id": "test"}}) + "\n"
            + json.dumps(
                {
                    "type": "event_msg",
                    "payload": {
                        "type": "token_count",
                        "rate_limits": {
                            "primary": {
                                "used_percent": 42.4,
                                "window_minutes": 10080,
                                "resets_at": int(time.time()) + 7200,
                            },
                            "secondary": {
                                "used_percent": 91,
                                "window_minutes": 60,
                                "resets_at": int(time.time()) + 600,
                            },
                        },
                    },
                }
            )
            + "\n"
        )

    def tearDown(self):
        self.temp.cleanup()

    def env(self):
        env = os.environ.copy()
        env.update(
            {
                "HOME": str(self.home),
                "AGENT_TABS_STATE_DIR": str(self.state),
                "AGENT_TABS_RUNTIME_DIR": str(self.state),
                "TMUX_PANE": "%99",
            }
        )
        return env

    def hook(self, event):
        return subprocess.run(
            ["python3", str(HOOK)],
            input=json.dumps(event),
            text=True,
            env=self.env(),
            capture_output=True,
            check=False,
        )

    def state_file(self):
        return self.state / "agents" / "codex-test-session.json"

    def event(self, name, **extra):
        event = {
            "session_id": "test-session",
            "hook_event_name": name,
            "cwd": str(ROOT),
            "model": "test-model",
            "transcript_path": str(self.transcript),
        }
        event.update(extra)
        return event

    def test_lifecycle_and_primary_usage(self):
        expected = {
            "SessionStart": "finished",
            "UserPromptSubmit": "working",
            "PermissionRequest": "needs-permission",
            "PostToolUse": "working",
            "Stop": "finished",
        }
        for event_name, status in expected.items():
            result = self.hook(self.event(event_name))
            self.assertEqual(result.returncode, 0, result.stderr)
            state = json.loads(self.state_file().read_text())
            self.assertEqual(state["status"], status)
            self.assertEqual(state["tmux_pane"], "%99")
            self.assertEqual(state["usage_percent"], 42)
            self.assertEqual(state["usage_window_minutes"], 10080)

        self.hook(self.event("UserPromptSubmit"))
        self.hook(self.event("SessionStart", source="compact"))
        self.assertEqual(json.loads(self.state_file().read_text())["status"], "working")

        missing = self.root / "missing.jsonl"
        self.hook(self.event("Stop", transcript_path=str(missing)))
        self.assertEqual(json.loads(self.state_file().read_text())["usage_percent"], 42)

        self.hook(self.event("SessionEnd"))
        self.assertFalse(self.state_file().exists())

    def test_malformed_input_never_fails(self):
        result = subprocess.run(
            ["python3", str(HOOK)], input="not-json", text=True, env=self.env(), check=False
        )
        self.assertEqual(result.returncode, 0)

    def test_usage_renders_primary_without_network(self):
        agents = self.state / "agents"
        agents.mkdir(parents=True)
        reset = int(time.time()) + 7200
        (agents / "codex-live.json").write_text(
            json.dumps(
                {
                    "agent": "codex",
                    "pid": os.getpid(),
                    "usage_percent": 42,
                    "usage_resets_at": reset,
                    "usage_window_minutes": 10080,
                    "usage_ts": time.time(),
                }
            )
        )
        result = subprocess.run(
            [str(USAGE)], text=True, env=self.env(), capture_output=True, check=True
        )
        self.assertIn("◎", result.stdout)
        self.assertIn("42%", result.stdout)
        self.assertNotIn("91%", result.stdout)

    def test_usage_discovers_direct_claude_and_grok_wrappers(self):
        agents = self.state / "agents"
        agents.mkdir(parents=True)
        now = int(time.time())
        for provider in ("claude", "grok"):
            (agents / f"{provider}-wrapper.json").write_text(
                json.dumps(
                    {
                        "agent": provider,
                        "pid": os.getpid(),
                        "status": "finished",
                        "ts": now,
                        "tmux_pane": "%99",
                    }
                )
            )
        # Fresh caches make this a rendering/discovery test only: neither
        # provider endpoint is contacted.
        reset = now + 7200
        (self.state / "usage.cache").write_text(
            f"{now - 300} {now} {reset} 1 1 23 0\n"
        )
        (self.state / "grok-usage.cache").write_text(
            f"{now - 300} {now} {reset} 1 1 31 0\n"
        )
        result = subprocess.run(
            [str(USAGE)], text=True, env=self.env(), capture_output=True, check=True
        )
        self.assertIn("✻", result.stdout)
        self.assertIn("23%", result.stdout)
        self.assertIn("𝚇", result.stdout)
        self.assertIn("31%", result.stdout)

    def test_recent_direct_finish_allows_due_grok_refresh(self):
        agents = self.state / "agents"
        agents.mkdir(parents=True)
        now = int(time.time())
        (agents / "grok-wrapper.json").write_text(
            json.dumps(
                {
                    "agent": "grok",
                    "pid": os.getpid(),
                    "status": "finished",
                    "ts": now,
                    "tmux_pane": "%99",
                }
            )
        )
        grok = self.home / ".grok"
        grok.mkdir()
        (grok / "auth.json").write_text(
            json.dumps({"credential": {"key": "test", "expires_at": "2099-01-01T00:00:00Z"}})
        )
        reset = now + 7200
        (self.state / "grok-usage.cache").write_text(
            f"{now - 500} {now - 500} {reset} 1 1 31 0\n"
        )
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        curl = fake_bin / "curl"
        curl.write_text(
            "#!/bin/sh\n"
            "printf '%s\\n' '{\"creditUsagePercent\":44,"
            "\"billingPeriodEnd\":\"2099-01-01T00:00:00Z\"}'\n"
        )
        curl.chmod(0o755)
        env = self.env()
        env.pop("TMUX", None)  # no working cache: the recent-finish edge is the only gate
        env["PATH"] = f"{fake_bin}{os.pathsep}{env['PATH']}"
        result = subprocess.run(
            [str(USAGE)], text=True, env=env, capture_output=True, check=True
        )
        self.assertIn("44%", result.stdout)


if __name__ == "__main__":
    unittest.main()
