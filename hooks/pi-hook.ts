/**
 * tmux-agent-tabs lifecycle recorder for the pi coding agent.
 *
 * Claude Code writes its own ~/.claude/sessions/*.json registry; hooks/hook.py
 * only refines status. pi has no such registry — its integration is an
 * in-process extension — so this writes one *self-contained* state file per pi
 * session into the plugin state dir's agents/ folder. tab-icon reads that dir
 * as a direct-status pass (no registry-join, no Claude bg-spare merge).
 *
 * Install: drop this file at ~/.pi/agent/extensions/pi-hook.ts — pi auto-discovers
 * any *.ts in that dir. No config, no deps (node stdlib only).
 *
 * Identity is the process pid: each pi session is its own process, and tab-icon
 * resolves the tmux window by walking the pid tree (and prunes dead sessions by
 * pid).
 *
 * Status, mirroring hook.py's mapping:
 *   session_start    -> "finished"  (fresh session, waiting for your first prompt)
 *   agent_start      -> "working"
 *   agent_end        -> "finished"  (turn done; "errored" if the run threw)
 *   session_shutdown -> file removed
 * pi exposes no permission-request event (tool approval rides the tool_call hook,
 * which has no "waiting on the user" signal), so there is no needs-permission
 * state — that one status is Claude-only.
 */

import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";

/** Mirrors scripts/paths.sh agent_tabs_state_dir(). */
function stateRoot(): string {
  const env = process.env.AGENT_TABS_STATE_DIR;
  if (env) return env;
  const home = os.homedir();
  const cfg = path.join(home, ".config", "tmux");
  if (fs.existsSync(cfg)) return path.join(cfg, "tmux-agent-tabs");
  const legacy = path.join(home, ".tmux");
  if (fs.existsSync(legacy)) return path.join(legacy, "tmux-agent-tabs");
  return path.join(cfg, "tmux-agent-tabs");
}

const STATE_DIR = path.join(stateRoot(), "agents");
const PID = process.pid;
const STATE_PATH = path.join(STATE_DIR, `${PID}.json`);

// Flatten to a single line and cap length, like hook.py does for messages.
function oneLine(s: string, max = 120): string {
  const flat = (s || "").replace(/\s+/g, " ").trim();
  return flat.length > max ? flat.slice(0, max - 3) + "..." : flat;
}

// Everything here must be best-effort: a status recorder must never disrupt pi.
function writeState(status: string, ctx: any, message = ""): void {
  try {
    fs.mkdirSync(STATE_DIR, { recursive: true });
    // ctx.cwd is authoritative per-event; fall back to the process cwd. ctx.model
    // is a Model object — its id is the display string (e.g. "deepseek/..."), and
    // its provider is the routing provider id (e.g. "openrouter", "anthropic").
    // The provider is what lets the usage bar tell an OpenRouter-routed session
    // from a direct-provider one with a slash-shaped model id.
    const cwd = (ctx && ctx.cwd) || process.cwd();
    const model = (ctx && ctx.model && (ctx.model.id || ctx.model.name)) || "";
    const provider = (ctx && ctx.model && ctx.model.provider) || "";
    const state = {
      agent: "pi",
      session_id: `pi-${PID}`,
      pid: PID,
      cwd,
      name: sessionName(cwd),
      model,
      provider,
      status,
      message: oneLine(message),
      // TMUX_PANE is inherited from the pane pi launched in (fallback for the
      // pid-walk jump), exactly as hook.py captures it for Claude.
      tmux_pane: process.env.TMUX_PANE || "",
      ts: Date.now() / 1000, // epoch seconds
    };
    // Atomic write so readers never see a half-written file.
    const tmp = `${STATE_PATH}.${PID}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(state));
    fs.renameSync(tmp, STATE_PATH);
  } catch {
    // swallow — never break a turn
  }
}

// pi's own session name if the user set one, else the working dir's basename.
let getName: (() => string | undefined) | null = null;
function sessionName(cwd: string): string {
  try {
    const n = getName && getName();
    if (n && n.trim()) return n.trim();
  } catch {
    /* ignore */
  }
  const base = path.basename(cwd || "");
  return base || "~";
}

function removeState(): void {
  try {
    fs.unlinkSync(STATE_PATH);
  } catch {
    /* already gone */
  }
}

export default function agentTabsRecorder(pi: any): void {
  // getSessionName lets a user-set name win over the cwd basename.
  getName = typeof pi.getSessionName === "function" ? () => pi.getSessionName() : null;

  pi.on("session_start", (_e: any, ctx: any) => writeState("finished", ctx));
  pi.on("agent_start", (_e: any, ctx: any) => writeState("working", ctx));
  pi.on("agent_end", (e: any, ctx: any) => {
    // AgentEndEvent carries the final messages; a trailing error message flips
    // the row to errored, otherwise the turn simply finished.
    const errored = endedWithError(e);
    writeState(errored ? "errored" : "finished", ctx);
  });
  pi.on("session_shutdown", () => removeState());

  // If pi dies without firing session_shutdown (crash, SIGKILL), the file lingers,
  // but tab-icon prunes it: it drops any agent row whose pid is no longer alive.
  process.on("exit", removeState);
}

// Best-effort: did this agent run end on an error? AgentEndEvent.messages is an
// array of AgentMessages; scan the last one for an error flag / role. Shapes vary
// across pi versions, so stay defensive and default to "not errored".
function endedWithError(e: any): boolean {
  try {
    const msgs = e && e.messages;
    if (!Array.isArray(msgs) || msgs.length === 0) return false;
    const last = msgs[msgs.length - 1];
    if (!last) return false;
    if (last.isError === true || last.error) return true;
    // Some tool-result errors surface as content entries flagged isError.
    if (Array.isArray(last.content))
      return last.content.some((c: any) => c && c.isError === true);
    return false;
  } catch {
    return false;
  }
}
