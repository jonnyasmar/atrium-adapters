// atrium.js — OpenCode plugin that forwards lifecycle events to the
// atrium CLI's `hook emit` interface. Installed by adapters/opencode/hooks.sh
// to ~/.config/opencode/plugins/atrium.js and registered in
// ~/.config/opencode/opencode.jsonc under the `plugin` array (opencode
// does NOT auto-discover from plugins/ in practice — explicit
// registration is required).
//
// Field name remapping (opencode-side → atrium-side): every emit
// translates opencode's camelCase keys (sessionID, tool, args) to
// atrium's snake_case contract (session_id, tool_name, tool_input).
// Without this remap, atrium's activity card shows no tool details.
//
// Marker line below is what hooks.sh uses to detect a stale install.
// ATRIUM_HOOK_MARKER=atrium-runtime-hook

import { spawn } from "node:child_process";
import {
  appendFileSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";

const ATRIUM_CLI = process.env.ATRIUM_CLI_PATH || "atrium";
const ATRIUM_PANE_ID = process.env.ATRIUM_PANE_ID || "";
const ATRIUM_ACTIVE = Boolean(process.env.ATRIUM) && Boolean(ATRIUM_PANE_ID);
const ATRIUM_DATA_DIR = process.env.ATRIUM_DATA_DIR || join(homedir(), ".atrium");
const CHAT_SDK_HOOKS = Boolean(process.env.ATRIUM_CHAT_SDK_HOOKS);

const DEBUG_LOG = process.env.ATRIUM_PLUGIN_LOG || join(tmpdir(), "atrium-opencode-plugin.log");
const DEBUG = process.env.ATRIUM_PLUGIN_DEBUG !== "0";

function debug(...parts) {
  if (!DEBUG) return;
  try {
    appendFileSync(
      DEBUG_LOG,
      `[${new Date().toISOString()}] [pane=${ATRIUM_PANE_ID || "?"}] ${parts
        .map((p) => (typeof p === "string" ? p : JSON.stringify(p)))
        .join(" ")}\n`,
    );
  } catch {
    // Best-effort.
  }
}

debug("atrium plugin loaded", { ATRIUM_ACTIVE, ATRIUM_CLI, ATRIUM_PANE_ID });

// Proof the plugin loaded in this pane. A pane whose OpenCode silently skipped
// the plugin (2.x rejecting a V1 definition, a bad config) has no guard, no
// activity and no context, and writes nothing: `hooks.sh pane-guard` reads this
// file, so "no marker" is "unguarded".
// A marker whose process is still running belongs to a live pane, however old.
function markerOwnerAlive(file) {
  try {
    const pid = JSON.parse(readFileSync(file, "utf8")).pid;
    if (!Number.isInteger(pid) || pid <= 0) return false;
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err?.code === "EPERM"; // alive, owned by someone else
  }
}

// Markers outlive their panes. At most once a day, a loading plugin drops the
// ones untouched for two weeks whose process is gone (a pane open longer keeps
// its marker), so `hooks.sh pane-guard` never walks the folder.
function pruneMarkers(dir) {
  const stamp = join(dir, ".pruned");
  const now = Date.now();
  try {
    if (now - statSync(stamp).mtimeMs < 86_400_000) return;
  } catch {
    // No stamp yet: prune.
  }
  try {
    for (const name of readdirSync(dir)) {
      if (!name.endsWith(".json")) continue;
      const file = join(dir, name);
      if (now - statSync(file).mtimeMs > 14 * 86_400_000 && !markerOwnerAlive(file)) unlinkSync(file);
    }
    writeFileSync(stamp, "");
  } catch (err) {
    debug("marker prune failed", String(err));
  }
}

let markerState = null;
function writeLoadedMarker(api, opencodeVersion, guard = {}) {
  if (!ATRIUM_ACTIVE) return;
  if (!markerState || (api !== "unknown" && markerState.api !== api)) {
    markerState = {
      paneId: ATRIUM_PANE_ID,
      api,
      opencodeVersion: opencodeVersion ?? null,
      pid: process.pid,
      loadedAt: new Date().toISOString(),
    };
  }
  Object.assign(markerState, guard);
  try {
    const dir = join(ATRIUM_DATA_DIR, "adapter-state", "opencode", "loaded");
    mkdirSync(dir, { recursive: true });
    pruneMarkers(dir);
    writeFileSync(join(dir, `${ATRIUM_PANE_ID}.json`), JSON.stringify(markerState));
  } catch (err) {
    debug("loaded marker failed", String(err));
  }
}

function stringify(value) {
  if (value == null) return "";
  if (typeof value === "string") return value;
  try {
    return JSON.stringify(value);
  } catch {
    return String(value);
  }
}

function emit(event, payload) {
  debug("emit", event, payload ?? {});
  if (!ATRIUM_ACTIVE) return;
  // Chat-sidecar sessions get activity from the chat runtime's turn bridge —
  // engine-side lifecycle emits double-feed the activity card and (with no
  // settling stop behind them) wedge it in "working".
  if (CHAT_SDK_HOOKS) return;
  try {
    const child = spawn(
      ATRIUM_CLI,
      [
        "hook",
        "emit",
        event,
        "--adapter",
        "opencode",
        "--pane-id",
        ATRIUM_PANE_ID,
        "--json",
      ],
      { stdio: ["pipe", "ignore", "ignore"] },
    );
    // A CLI that exits before reading the payload closes the pipe; the write
    // then fails with EPIPE, which must not take the agent down with it.
    child.stdin.on("error", (err) => debug("emit stdin", String(err)));
    child.on("error", (err) => debug("emit spawn", String(err)));
    child.on("exit", (code) => code && debug("emit exit", event, code));
    child.stdin.write(JSON.stringify(payload ?? {}));
    child.stdin.end();
    child.unref();
  } catch (err) {
    debug("emit failed", String(err));
  }
}

// Run an atrium CLI command and capture its stdout (vs. emit()'s fire-
// and-forget). Used by the system-prompt transform to fetch context to
// inject. Fail-open: any error / timeout resolves to "" so a slow or
// unreachable CLI never blocks opencode's request.
function runAtriumCapture(args, stdin, timeoutMs = 2500, late = "") {
  if (!ATRIUM_ACTIVE) return Promise.resolve("");
  return new Promise((resolve) => {
    let out = "";
    let settled = false;
    const finish = (v) => {
      if (!settled) {
        settled = true;
        resolve(v);
      }
    };
    try {
      const child = spawn(ATRIUM_CLI, args, { stdio: ["pipe", "pipe", "ignore"] });
      const timer = setTimeout(() => {
        try {
          child.kill("SIGKILL");
        } catch {
          /* already gone */
        }
        finish(late);
      }, timeoutMs);
      child.stdout.on("data", (d) => {
        out += d.toString();
      });
      child.on("close", () => {
        clearTimeout(timer);
        finish(out);
      });
      child.on("error", () => {
        clearTimeout(timer);
        finish("");
      });
      child.stdin.on("error", () => {
        // EPIPE from a CLI that exited without reading; `close` settles.
      });
      if (stdin != null) child.stdin.write(stdin);
      child.stdin.end();
    } catch {
      finish("");
    }
  });
}

// atrium's catastrophic-command guard: `atrium guard check` refuses only a
// shell command that could erase /, the home folder, system folders or a disk.
// Throwing fails the tool call before it runs, and opencode hands the model
// the message. Runs in chat panes too (`opencode acp` loads this plugin) and
// fails open: an atrium CLI from before `guard` or unreadable output allows.
// No answer in time refuses.
//
// Keyed on the payload, never the tool's name: OpenCode 1.x calls its shell
// tool `bash`, 2.x calls it `shell`, and an MCP shell server or a Code Mode
// nested call arrives as `<server>_<tool>`. Any input with a string `command`
// or `cmd` goes through the guard.
// POSIX single-quote an argv word so a joined argv keeps its word boundaries:
// ["bash","-c","rm -rf ~"] must reach the guard as `bash -c 'rm -rf ~'`.
function shellQuote(word) {
  return /^[A-Za-z0-9_\/.:=@%+,-]+$/.test(word) ? word : `'${word.replaceAll("'", "'\\''")}'`;
}

function commandsOf(input) {
  if (!input || typeof input !== "object") return [];
  const found = [];
  for (const key of ["command", "cmd"]) {
    const v = input[key];
    if (typeof v === "string" && v.length > 0) found.push(v);
    else if (Array.isArray(v) && v.length > 0 && v.every((x) => typeof x === "string")) {
      found.push(v.map(shellQuote).join(" "));
    }
  }
  return found;
}

// The guard refuses a relative cwd it cannot judge by allowing, so the plugin
// resolves one first: `~` and `~/x` to the home folder, anything else relative
// against `base` (the plugin's location on 2.x, the process directory on 1.x).
function absoluteCwd(cwd, base) {
  let c = cwd;
  if (c === "~") c = homedir();
  else if (c.startsWith("~/") || (process.platform === "win32" && c.startsWith("~\\"))) {
    // `~\` is a home shorthand only where `\` is a path separator.
    c = join(homedir(), c.slice(2));
  }
  return resolve(base || process.cwd(), c);
}

// The guard fails open (an old CLI or an unreadable answer allows),
// like the other adapters, but never silently: each failure is logged and the
// pane's marker says `degraded`, which `hooks.sh pane-guard` reports.
function guardFailed(reason, command) {
  try {
    appendFileSync(
      DEBUG_LOG,
      `[${new Date().toISOString()}] [pane=${ATRIUM_PANE_ID || "?"}] guard unavailable (allowed): ${reason}\n`,
    );
  } catch {
    // Best-effort.
  }
  debug("guard unavailable for", command);
  // Sticky for the process: the first failure's time and reason are kept.
  if (markerState?.guard === "degraded") return;
  writeLoadedMarker("unknown", null, {
    guard: "degraded",
    guardReason: `the command guard failed open at least once: ${reason}`,
    guardFirstFailedAt: new Date().toISOString(),
  });
}

async function refuseCatastrophicCommand(input, fallbackCwd) {
  if (!ATRIUM_ACTIVE) return;
  // Every command-like value is checked, so a payload carrying both `command`
  // and `cmd` cannot hide a catastrophic one behind a harmless other. Each
  // check asks the guard afresh: a verdict can depend on a script's contents,
  // which may change between two calls with the same text.
  for (const command of commandsOf(input)) await refuseOne(command, input, fallbackCwd);
}

// The answer when the guard has none after 4 seconds: a busy computer must not
// switch it off (ATR-6692).
const GUARD_TOO_SLOW = JSON.stringify({
  verdict: "refuse",
  message:
    "atrium could not check this for safety within 4 seconds, so it did not run. This computer is probably very busy. Wait a moment, then try the same thing again.",
});

async function refuseOne(command, input, fallbackCwd) {
  const cwdField = input.workdir ?? input.cwd;
  const cwd = absoluteCwd(typeof cwdField === "string" && cwdField ? cwdField : ".", fallbackCwd);
  const out = await runAtriumCapture(
    ["guard", "check", "--command", command, "--cwd", cwd, "--format", "json"],
    null,
    4000,
    GUARD_TOO_SLOW,
  );
  let verdict;
  try {
    verdict = JSON.parse(out);
  } catch {
    guardFailed(out.trim() ? "unreadable answer" : "no answer (old CLI or error)", command);
    return;
  }
  if (verdict?.verdict === "refuse" && typeof verdict.message === "string") {
    debug("guard refused", command);
    throw new Error(verdict.message);
  }
}

// Fetch the pipeline context (Epic 77/78) from the hook server's
// context_injection route for a given injectable event. atrium's context
// providers assemble an envelope that rides the `atriumContext` field of the
// /api/adapter/opencode/<event> JSON response (the same contract claude-code
// uses via inject-context.sh). opencode delivers it by pushing the string onto
// the system prompt in chat.system.transform (its only same-turn injection
// primitive — it runs on every provider request, including the tool-loop
// continuation after a tool runs, so PostToolUse context rides the next
// transform). `event` is the kebab-case event path (session-start |
// user-prompt-submit | post-tool-use). Fail-open: any error / timeout /
// missing port resolves to "" so a slow or unreachable hook server never blocks
// opencode's request.
async function fetchPipelineContext(event, sessionID, model, timeoutMs = 2000) {
  if (!ATRIUM_ACTIVE) return "";
  try {
    // Hook server port is written by the running app, per data dir.
    let port = "";
    try {
      port = readFileSync(join(ATRIUM_DATA_DIR, "hook-port"), "utf8").trim();
    } catch {
      return ""; // no port file ⇒ no running server ⇒ nothing to inject
    }
    if (!port) return "";

    // Native-ish payload mirroring what the corresponding hook would carry.
    const payload = JSON.stringify({
      session_id: sessionID ?? null,
      model: model ?? null,
    });

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    let res;
    try {
      res = await fetch(`http://127.0.0.1:${port}/api/adapter/opencode/${event}`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "X-Atrium-Pane-Id": ATRIUM_PANE_ID,
        },
        body: payload,
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timer);
    }
    if (!res || !res.ok) return "";
    const data = await res.json();
    const ctx = data?.atriumContext;
    return typeof ctx === "string" ? ctx : "";
  } catch {
    return "";
  }
}

// Extract the injected context string from a resolve-prompt-sigils response
// (claude-shaped hookSpecificOutput envelope); "" for the no-op `{}` envelope.
function parseAdditionalContext(raw) {
  if (!raw.trim()) return "";
  try {
    const j = JSON.parse(raw);
    const ctx = j?.hookSpecificOutput?.additionalContext;
    return typeof ctx === "string" ? ctx : "";
  } catch {
    return "";
  }
}

// The SessionStart manifest (atrium-context.md + skills) is session-stable,
// so fetch it once and reuse across requests rather than re-shelling out
// on every system-prompt build.
let manifestCache = null;
// Latest user prompt awaiting `+name` sigil resolution. Captured in
// chat.message (which carries the prompt text) and consumed by the next
// system.transform (which has no prompt of its own), then cleared so
// tool-loop continuation requests don't re-resolve a stale prompt.
let pendingSigilPrompt = null;
// Epic 78 Story 78.3 — pipeline atriumContext delivery for the new injectable
// events. opencode's only same-turn injection primitive is system.transform,
// which runs on every provider request; we gate the per-event pipeline fetch on
// a flag set by the lifecycle handler that fired, then clear it so a tool-loop
// continuation doesn't re-inject. UserPromptSubmit ⇐ chat.message;
// PostToolUse ⇐ tool.execute.after (its context rides the NEXT transform, the
// continuation request after the tool runs).
let pendingUserPromptInject = false;
let pendingPostToolInject = false;

// Module-level state: remember the most recent assistant message text so
// we can attach it to the `stop` event. opencode doesn't deliver it in
// any hook input — it streams through the catch-all `event` bus across
// two event types with a timing gotcha:
//
//   message.part.updated  carries part.type="text" + part.text + part.messageID
//                         (the accumulated final string) — but NO role.
//   message.updated       carries properties.info.id + properties.info.role
//                         — but NO text.
//
// And empirically message.part.updated arrives BEFORE message.updated
// for the same messageID, so we can't gate text capture on "is this
// assistant?" at part-update time. Solution: index text by messageID as
// it streams in, and promote to lastAssistantMessage when message.updated
// later confirms the role.
let lastAssistantMessage = null;
let lastSessionId = null;
const messageTexts = new Map(); // messageID → latest text

function maybeCaptureAssistantText(event) {
  if (!event || typeof event !== "object") return;
  const t = event.type;
  const props = event.properties;
  if (!props) return;

  if (t === "message.part.updated") {
    const part = props.part;
    if (
      part?.type === "text" &&
      typeof part.text === "string" &&
      part.text.length > 0 &&
      part.messageID
    ) {
      messageTexts.set(part.messageID, part.text);
    }
    return;
  }

  if (t === "message.updated") {
    const info = props.info;
    if (info?.id && info?.role === "assistant") {
      const text = messageTexts.get(info.id);
      if (text) lastAssistantMessage = text;
    }
  }
}

export const AtriumPlugin = async (_input, _options) => {
  debug("AtriumPlugin factory invoked");
  writeLoadedMarker("v1", null);
  return {
    // ── Catch-all event bus. opencode emits session.created /
    // session.idle / session.deleted / session.error / message.updated /
    // permission.asked through this channel (see Event union in
    // @opencode-ai/sdk). We use it for session-lifecycle bridging AND
    // for assistant-message capture (no hook input exposes assistant
    // text directly).
    event: async ({ event }) => {
      const t = event?.type;
      debug("event", t);
      // Dump message.* event shapes once per type so we can see what
      // fields actually carry the assistant text.
      if (t && t.startsWith("message.")) {
        debug("event-payload", t, event);
      }
      maybeCaptureAssistantText(event);
      switch (t) {
        case "session.created": {
          const sid = event.properties?.info?.id ?? event.properties?.session?.id ?? null;
          if (sid) lastSessionId = sid;
          emit("session-start", { session_id: lastSessionId });
          break;
        }
        case "session.idle": {
          const sid = event.properties?.sessionID ?? lastSessionId;
          emit("stop", {
            session_id: sid,
            last_assistant_message: lastAssistantMessage,
          });
          // Reset for the next turn. Keep messageTexts intact so it
          // doesn't get GC'd mid-stream of the next reply.
          lastAssistantMessage = null;
          break;
        }
        // Tagged with the session the event names, never `lastSessionId`:
        // a child session's tool calls move `lastSessionId`, and atrium
        // refuses a chat pane's events from a session it isn't running, so a
        // parent's error Stop tagged with a child's id was dropped as the
        // child's. An event that names no session goes untagged: atrium
        // takes it as the pane's.
        case "session.deleted":
          emit("session-end", {
            session_id: event.properties?.info?.id ?? event.properties?.sessionID ?? null,
          });
          break;
        case "session.error":
          emit("stop", { session_id: event.properties?.sessionID ?? null, error: true });
          break;
      }
    },

    // ── Per-turn signal: user sent a new chat message. Maps to atrium
    // user-prompt-submit. Translate sessionID → session_id and lift the
    // prompt text from the output message parts.
    "chat.message": async (input, output) => {
      if (input?.sessionID) lastSessionId = input.sessionID;
      const userText = (output?.parts ?? [])
        .filter((p) => p?.type === "text" && typeof p.text === "string")
        .map((p) => p.text)
        .join("");
      emit("user-prompt-submit", {
        session_id: input?.sessionID,
        user_prompt: userText || null,
      });
      // Hand the prompt to the next system.transform for sigil resolution.
      if (userText) pendingSigilPrompt = userText;
      // Mark the UserPromptSubmit pipeline atriumContext for the next transform.
      pendingUserPromptInject = true;
    },

    // ── Tool lifecycle. opencode's hook signature is (input, output)
    // where the BEFORE hook may mutate output.args, and the AFTER hook
    // receives input.args plus the executed output. We translate to
    // atrium's tool_name + tool_input (+ tool_response on after).
    "tool.execute.before": async (input, output) => {
      if (input?.sessionID) lastSessionId = input.sessionID;
      emit("pre-tool-use", {
        session_id: input?.sessionID,
        tool_name: input?.tool,
        tool_input: stringify(output?.args),
      });
      await refuseCatastrophicCommand(output?.args);
    },
    "tool.execute.after": async (input, output) => {
      if (input?.sessionID) lastSessionId = input.sessionID;
      emit("post-tool-use", {
        session_id: input?.sessionID,
        tool_name: input?.tool,
        tool_input: stringify(input?.args),
        tool_response: stringify(output?.output),
      });
      // Mark the PostToolUse pipeline atriumContext for the NEXT transform —
      // the tool-loop continuation request after this tool runs (system.transform
      // is opencode's only inject point; there's no return-based after-tool hook).
      pendingPostToolInject = true;
    },

    // ── Permission flow.
    "permission.ask": async (input, _output) => {
      emit("permission-request", { session_id: input?.sessionID ?? null, permission: input });
    },

    // ── Context injection. opencode has no return-based prompt hook, but
    // the system prompt is assembled through this transform: pushing onto
    // output.system adds system-prompt segments for the request. This is
    // opencode's same-turn injection primitive — the equivalent of Claude's
    // UserPromptSubmit additionalContext / pi's before_agent_start, and it
    // runs on every provider request (including tool-loop continuations). We
    // use it to deliver the atrium SessionStart manifest (atrium-context.md +
    // skills, telling the agent it runs inside atrium and how to drive it),
    // the Epic 77 run-command pipeline context (atriumContext from the hook
    // server, this adapter's SessionStart-equivalent delivery), the Epic 78
    // Story 78.3 pipeline atriumContext for UserPromptSubmit (after a user
    // message) and PostToolUse (on the continuation after a tool runs), and the
    // resolved `+name` sigil bodies. Every fetch is fail-open.
    "experimental.chat.system.transform": async (input, output) => {
      if (CHAT_SDK_HOOKS || !ATRIUM_ACTIVE || !output || !Array.isArray(output.system)) return;
      if (manifestCache == null) {
        const m = await runAtriumCapture([
          "skills",
          "resolve-manifest",
          "--pane-id",
          ATRIUM_PANE_ID,
          "--adapter",
          "opencode",
        ]);
        if (m.trim()) manifestCache = m;
      }
      if (manifestCache) output.system.push(manifestCache);
      // SessionStart run-command pipeline context (atriumContext) from the hook
      // server. Re-fetched per request (it's session/run-state dependent, unlike
      // the session-stable manifest); fail-open skips the push on any error.
      const runCtx = await fetchPipelineContext("session-start", input?.sessionID, input?.model);
      if (runCtx) output.system.push(runCtx);
      // UserPromptSubmit pipeline atriumContext — fetched once per user message
      // (flag set in chat.message), then cleared so tool-loop continuations
      // don't re-inject. Fail-open.
      let upsCtx = "";
      if (pendingUserPromptInject) {
        pendingUserPromptInject = false;
        upsCtx = await fetchPipelineContext("user-prompt-submit", input?.sessionID, input?.model);
        if (upsCtx) output.system.push(upsCtx);
      }
      // PostToolUse pipeline atriumContext — fetched on the continuation request
      // after a tool runs (flag set in tool.execute.after), then cleared.
      // Fail-open.
      let postCtx = "";
      if (pendingPostToolInject) {
        pendingPostToolInject = false;
        postCtx = await fetchPipelineContext("post-tool-use", input?.sessionID, input?.model);
        if (postCtx) output.system.push(postCtx);
      }
      // Per-prompt `+name` sigil bodies — resolve once per user message
      // (the prompt was captured in chat.message), then clear so tool-loop
      // continuation requests don't re-inject a stale prompt's sigils.
      let sigilCtx = "";
      if (pendingSigilPrompt != null) {
        const p = pendingSigilPrompt;
        pendingSigilPrompt = null;
        const sigilOut = await runAtriumCapture(
          ["skills", "resolve-prompt-sigils", "--pane-id", ATRIUM_PANE_ID, "--adapter", "opencode"],
          JSON.stringify({ prompt: p }),
        );
        sigilCtx = parseAdditionalContext(sigilOut);
        if (sigilCtx) output.system.push(sigilCtx);
      }
      debug("system.transform inject", {
        manifest: Boolean(manifestCache),
        runCommand: runCtx.length > 0,
        userPromptSubmit: upsCtx.length > 0,
        postToolUse: postCtx.length > 0,
        sigils: sigilCtx.length > 0,
      });
    },
  };
};

// ── OpenCode 2.x (V2 plugin API) ────────────────────────────────────────────
// 2.x does not run a V1 plugin function: it wants a default-exported
// definition with an `id` and a `setup(ctx)`, which registers hooks on the
// domain that owns each operation. The V2 events carry their own `sessionID`,
// so every emit is tagged with the session the event names (ATR-2610), never
// a "last session" — a child session's tool calls would otherwise relabel its
// parent's.

// Per-session state, dropped on session.deleted.
const v2Sessions = new Map();
function v2State(sessionID) {
  let st = v2Sessions.get(sessionID);
  if (!st) {
    st = {
      started: false,
      lastAssistantMessage: null,
      sigilPrompt: null,
      userPromptInject: false,
      postToolInject: false,
    };
    v2Sessions.set(sessionID, st);
  }
  return st;
}

function v2SessionStart(sessionID) {
  const st = v2State(sessionID);
  if (st.started) return st;
  st.started = true;
  emit("session-start", { session_id: sessionID });
  return st;
}

function v2OnEvent(event) {
  const t = event?.type;
  const d = event?.data ?? {};
  if (typeof t !== "string") return;
  const sid = d.sessionID ?? d.info?.id ?? null;
  switch (t) {
    case "session.created":
      if (sid) v2SessionStart(sid);
      break;
    case "session.execution.started":
      if (sid) v2SessionStart(sid);
      break;
    case "session.text.ended":
      if (sid && typeof d.text === "string" && d.text.length > 0) {
        v2State(sid).lastAssistantMessage = d.text;
      }
      break;
    case "session.execution.succeeded":
    case "session.execution.interrupted":
    case "session.execution.failed": {
      if (!sid) break;
      const st = v2State(sid);
      const payload = { session_id: sid, last_assistant_message: st.lastAssistantMessage };
      if (t === "session.execution.failed") payload.error = true;
      emit("stop", payload);
      st.lastAssistantMessage = null;
      break;
    }
    case "session.deleted":
      emit("session-end", { session_id: sid });
      if (sid) v2Sessions.delete(sid);
      break;
  }
}

async function v2Context(event) {
  if (CHAT_SDK_HOOKS || !ATRIUM_ACTIVE || !Array.isArray(event?.system)) return;
  const sid = event.sessionID;
  const st = v2State(sid);
  const push = (text) => {
    if (text) event.system.push({ type: "text", text });
  };
  if (manifestCache == null) {
    const m = await runAtriumCapture([
      "skills",
      "resolve-manifest",
      "--pane-id",
      ATRIUM_PANE_ID,
      "--adapter",
      "opencode",
    ]);
    if (m.trim()) manifestCache = m;
  }
  push(manifestCache);
  const runCtx = await fetchPipelineContext("session-start", sid, event.model);
  push(runCtx);
  let upsCtx = "";
  if (st.userPromptInject) {
    st.userPromptInject = false;
    upsCtx = await fetchPipelineContext("user-prompt-submit", sid, event.model);
    push(upsCtx);
  }
  let postCtx = "";
  if (st.postToolInject) {
    st.postToolInject = false;
    postCtx = await fetchPipelineContext("post-tool-use", sid, event.model);
    push(postCtx);
  }
  let sigilCtx = "";
  if (st.sigilPrompt != null) {
    const p = st.sigilPrompt;
    st.sigilPrompt = null;
    const sigilOut = await runAtriumCapture(
      ["skills", "resolve-prompt-sigils", "--pane-id", ATRIUM_PANE_ID, "--adapter", "opencode"],
      JSON.stringify({ prompt: p }),
    );
    sigilCtx = parseAdditionalContext(sigilOut);
    push(sigilCtx);
  }
  debug("context inject", {
    manifest: Boolean(manifestCache),
    runCommand: runCtx.length > 0,
    userPromptSubmit: upsCtx.length > 0,
    postToolUse: postCtx.length > 0,
    sigils: sigilCtx.length > 0,
  });
}

const AtriumV2 = {
  id: "atrium",
  async setup(ctx) {
    // OpenCode 1.19 also calls `setup` on a default-exported definition, with
    // a context that has no V2 domains (and it runs `server()` as well). Only a
    // real 2.x context registers anything: otherwise the V1 hooks are the plugin.
    if (typeof ctx?.tool?.hook !== "function" || typeof ctx?.session?.hook !== "function") {
      debug("AtriumV2 setup skipped: not a 2.x context");
      return;
    }
    const directory = ctx.location?.directory;
    debug("AtriumV2 setup", { opencode: ctx.app?.version, directory });

    // The guard: any tool whose input carries a command (the built-in `shell`,
    // an MCP shell server, a Code Mode nested call), plus the shell itself.
    await ctx.tool.hook("execute.before", async (event) => {
      emit("pre-tool-use", {
        session_id: event.sessionID,
        tool_name: event.tool,
        tool_input: stringify(event.input),
      });
      await refuseCatastrophicCommand(event.input, directory);
    });
    await ctx.tool.hook("execute.after", (event) => {
      emit("post-tool-use", {
        session_id: event.sessionID,
        tool_name: event.tool,
        tool_input: stringify(event.input),
        tool_response: stringify(event.status === "error" ? event.error : event.result?.output),
      });
      v2State(event.sessionID).postToolInject = true;
    });
    await ctx.shell.hook("create.before", async (event) => {
      await refuseCatastrophicCommand({ command: event.command, cwd: event.cwd }, directory);
    });

    await ctx.session.hook("prompt", (event) => {
      const text = typeof event.prompt?.text === "string" ? event.prompt.text : "";
      const st = v2SessionStart(event.sessionID);
      emit("user-prompt-submit", { session_id: event.sessionID, user_prompt: text || null });
      if (text) st.sigilPrompt = text;
      st.userPromptInject = true;
    });
    await ctx.session.hook("context", v2Context);

    // Only a decision that will prompt the user is a permission request.
    await ctx.permission.hook("evaluate", (event) => {
      if (event.effect !== "ask") return;
      emit("permission-request", {
        session_id: event.sessionID,
        permission: { action: event.action, resources: event.resources },
      });
    });

    const controller = new AbortController();
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
          v2OnEvent(event);
        }
      } catch (err) {
        if (!controller.signal.aborted) debug("event stream ended", String(err));
      }
    })();
    // Only now: a registration that threw above must not read as guarded.
    writeLoadedMarker("v2", ctx.app?.version);
    return () => controller.abort();
  },
};

// V1 (1.x) reads `server()` (or the named/function export on releases before
// 1.18.29); V2 (2.x) reads `id` + `setup()` and ignores `server()`.
export default { ...AtriumV2, server: AtriumPlugin };
