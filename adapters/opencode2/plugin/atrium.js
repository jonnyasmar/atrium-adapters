// atrium.js — OpenCode 2 dual V1/V2 plugin that forwards lifecycle events to
// the atrium CLI's `hook emit` interface. Installed by adapters/opencode2/hooks.sh
// as a directory plugin at ~/.config/opencode/plugins/atrium/index.js (+
// package.json), which OpenCode 2.x auto-discovers from plugins/ without
// registering in the shared opencode.json (registering would cause OpenCode 1.x
// to double-load both atrium.js and atrium/).
//
// Field name remapping (opencode-side → atrium-side): every emit
// translates opencode's camelCase keys (sessionID, tool, args/input) to
// atrium's snake_case contract (session_id, tool_name, tool_input).
//
// Marker line below is what hooks.sh uses to detect an atrium-owned install.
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

const ADAPTER_NAME = process.env.ATRIUM_ADAPTER_NAME?.trim() || "opencode2";
const ATRIUM_CLI = process.env.ATRIUM_CLI_PATH || "atrium";
const ATRIUM_PANE_ID = process.env.ATRIUM_PANE_ID || "";
const ATRIUM_ACTIVE = Boolean(process.env.ATRIUM) && Boolean(ATRIUM_PANE_ID);
const ATRIUM_DATA_DIR = process.env.ATRIUM_DATA_DIR || join(homedir(), ".atrium");
const CHAT_SDK_HOOKS = Boolean(process.env.ATRIUM_CHAT_SDK_HOOKS);

// Opt-in verbose logging (`ATRIUM_PLUGIN_DEBUG=1`) so the temp log never grows
// unbounded in production; guard fail-open warnings still log unconditionally.
const DEBUG_LOG =
  process.env.ATRIUM_PLUGIN_LOG || join(tmpdir(), `atrium-${ADAPTER_NAME}-plugin.log`);
const DEBUG = process.env.ATRIUM_PLUGIN_DEBUG === "1";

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

debug("atrium plugin loaded", { ADAPTER_NAME, ATRIUM_ACTIVE, ATRIUM_CLI, ATRIUM_PANE_ID });

// Proof the plugin loaded in this pane (`hooks.sh pane-guard` reads this
// marker; a marker whose writing process is still alive is kept across prunes).
function markerOwnerAlive(file) {
  try {
    const pid = JSON.parse(readFileSync(file, "utf8")).pid;
    if (!Number.isInteger(pid) || pid <= 0) return false;
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err?.code === "EPERM";
  }
}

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
    const dir = join(ATRIUM_DATA_DIR, "adapter-state", ADAPTER_NAME, "loaded");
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
  if (CHAT_SDK_HOOKS) return;
  try {
    const child = spawn(
      ATRIUM_CLI,
      [
        "hook",
        "emit",
        event,
        "--adapter",
        ADAPTER_NAME,
        "--pane-id",
        ATRIUM_PANE_ID,
        "--json",
      ],
      { stdio: ["pipe", "ignore", "ignore"] },
    );
    // A CLI that exits before reading the payload closes the pipe; EPIPE must
    // not take the agent process down with it.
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

function runAtriumCapture(args, stdin, timeoutMs = 2500, late = "") {
  if (!ATRIUM_ACTIVE) return Promise.resolve("");
  return new Promise((resolveCapture) => {
    let out = "";
    let settled = false;
    const finish = (v) => {
      if (!settled) {
        settled = true;
        resolveCapture(v);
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

// Catastrophic-command guard: keyed on the payload (`command`/`cmd`), never
// the tool name, so 2.x `shell`, MCP shell servers, and Code Mode nested calls
// are all checked. Fails open on an old CLI or unreadable output, logging the
// failure and marking the pane marker `degraded`. No answer in time refuses.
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

function absoluteCwd(cwd, base) {
  let c = cwd;
  if (c === "~") c = homedir();
  else if (c.startsWith("~/") || (process.platform === "win32" && c.startsWith("~\\"))) {
    c = join(homedir(), c.slice(2));
  }
  return resolve(base || process.cwd(), c);
}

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
  if (markerState?.guard === "degraded") return;
  writeLoadedMarker("unknown", null, {
    guard: "degraded",
    guardReason: `the command guard failed open at least once: ${reason}`,
    guardFirstFailedAt: new Date().toISOString(),
  });
}

async function refuseCatastrophicCommand(input, fallbackCwd) {
  if (!ATRIUM_ACTIVE) return;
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

async function fetchPipelineContext(event, sessionID, model, timeoutMs = 2000) {
  if (!ATRIUM_ACTIVE) return "";
  try {
    let port = "";
    try {
      port = readFileSync(join(ATRIUM_DATA_DIR, "hook-port"), "utf8").trim();
    } catch {
      return "";
    }
    if (!port) return "";

    const payload = JSON.stringify({
      session_id: sessionID ?? null,
      model: model ?? null,
    });

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    let res;
    try {
      res = await fetch(`http://127.0.0.1:${port}/api/adapter/${ADAPTER_NAME}/${event}`, {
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

let manifestCache = null;
let pendingSigilPrompt = null;
let pendingUserPromptInject = false;
let pendingPostToolInject = false;
let lastAssistantMessage = null;
let lastSessionId = null;
const messageTexts = new Map();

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
    event: async ({ event }) => {
      const t = event?.type;
      debug("event", t);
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
          lastAssistantMessage = null;
          break;
        }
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
      if (userText) pendingSigilPrompt = userText;
      pendingUserPromptInject = true;
    },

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
      pendingPostToolInject = true;
    },

    "permission.ask": async (input, _output) => {
      emit("permission-request", { session_id: input?.sessionID ?? null, permission: input });
    },

    "experimental.chat.system.transform": async (input, output) => {
      if (CHAT_SDK_HOOKS || !ATRIUM_ACTIVE || !output || !Array.isArray(output.system)) return;
      if (manifestCache == null) {
        const m = await runAtriumCapture([
          "skills",
          "resolve-manifest",
          "--pane-id",
          ATRIUM_PANE_ID,
          "--adapter",
          ADAPTER_NAME,
        ]);
        if (m.trim()) manifestCache = m;
      }
      if (manifestCache) output.system.push(manifestCache);
      const runCtx = await fetchPipelineContext("session-start", input?.sessionID, input?.model);
      if (runCtx) output.system.push(runCtx);
      let upsCtx = "";
      if (pendingUserPromptInject) {
        pendingUserPromptInject = false;
        upsCtx = await fetchPipelineContext("user-prompt-submit", input?.sessionID, input?.model);
        if (upsCtx) output.system.push(upsCtx);
      }
      let postCtx = "";
      if (pendingPostToolInject) {
        pendingPostToolInject = false;
        postCtx = await fetchPipelineContext("post-tool-use", input?.sessionID, input?.model);
        if (postCtx) output.system.push(postCtx);
      }
      let sigilCtx = "";
      if (pendingSigilPrompt != null) {
        const p = pendingSigilPrompt;
        pendingSigilPrompt = null;
        const sigilOut = await runAtriumCapture(
          ["skills", "resolve-prompt-sigils", "--pane-id", ATRIUM_PANE_ID, "--adapter", ADAPTER_NAME],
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
// Every V2 event carries its own `sessionID`; tag every emit with that session
// (never a shared "last session") so child-session tool calls never relabel
// their parent's events.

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
      ADAPTER_NAME,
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
      ["skills", "resolve-prompt-sigils", "--pane-id", ATRIUM_PANE_ID, "--adapter", ADAPTER_NAME],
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
    if (typeof ctx?.tool?.hook !== "function" || typeof ctx?.session?.hook !== "function") {
      debug("AtriumV2 setup skipped: not a 2.x context");
      return;
    }
    const directory = ctx.location?.directory;
    debug("AtriumV2 setup", { opencode: ctx.app?.version, directory });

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
      // opencode2-launch.sh points XDG_STATE_HOME at a private model.json copy;
      // tools the agent runs must see the user's real state dir.
      const realState = process.env.ATRIUM_OC2_REAL_XDG_STATE_HOME;
      if (realState !== undefined && event.env && typeof event.env === "object") {
        event.env.XDG_STATE_HOME = realState || join(homedir(), ".local", "state");
      }
    });

    await ctx.session.hook("prompt", (event) => {
      const text = typeof event.prompt?.text === "string" ? event.prompt.text : "";
      const st = v2SessionStart(event.sessionID);
      emit("user-prompt-submit", { session_id: event.sessionID, user_prompt: text || null });
      if (text) st.sigilPrompt = text;
      st.userPromptInject = true;
    });
    await ctx.session.hook("context", v2Context);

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
    writeLoadedMarker("v2", ctx.app?.version);
    return () => controller.abort();
  },
};

export default { ...AtriumV2, server: AtriumPlugin };
