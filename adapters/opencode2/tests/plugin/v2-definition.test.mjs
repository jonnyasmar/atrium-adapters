// v2-definition.test.mjs — verifies the opencode2 dual V1/V2 plugin under
// OpenCode 2.x (V2 setup API) and 1.x (V1 server API) with `opencode2` adapter identity.
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), "atrium-opencode2-v2-"));
const emits = join(tmp, "emits.log");
const adaptersLog = join(tmp, "adapters.log");
const guards = join(tmp, "guards.log");
const cli = join(tmp, "atrium");
writeFileSync(emits, "");
writeFileSync(adaptersLog, "");
writeFileSync(guards, "");
writeFileSync(
  cli,
  `#!/usr/bin/env bash
if [ "$1" = hook ] && [ "$2" = emit ]; then
  payload="$(cat)"
  printf '%s\\n' "$5" >>"${adaptersLog}"
  printf '%s %s\\n' "$3" "$(printf '%s' "$payload" | jq -c '[.session_id // "-", (.user_prompt // ""), (.tool_name // ""), (.last_assistant_message // ""), (.error // false)] | join("|")' | tr -d '"')" >>"${emits}"
elif [ "$1" = guard ]; then
  echo "$*" >>"${guards}"
  case "$*" in
    *atrium-canary*) echo '{"verdict":"refuse","message":"refused by the guard"}' ;;
    *atrium-garbage*) echo 'not json' ;;
    *) echo '{"verdict":"allow"}' ;;
  esac
fi
exit 0
`,
);
chmodSync(cli, 0o755);

Object.assign(process.env, {
  ATRIUM: "1",
  ATRIUM_PANE_ID: "test-pane",
  ATRIUM_CLI_PATH: cli,
  ATRIUM_DATA_DIR: tmp,
  ATRIUM_PLUGIN_DEBUG: "0",
  ATRIUM_PLUGIN_LOG: join(tmp, "plugin.log"),
});
delete process.env.ATRIUM_ADAPTER_NAME;
delete process.env.ATRIUM_CHAT_SDK_HOOKS;

const plugin = join(tmp, "atrium.mjs");
copyFileSync(join(here, "../../plugin/atrium.js"), plugin);
const mod = await import(pathToFileURL(plugin).href);

const cases = [];
const check = (name, ok, detail = "") => cases.push({ name, ok: Boolean(ok), detail });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function emitted(prefix, count = 1, waitMs = 5000) {
  const deadline = Date.now() + waitMs;
  let lines = [];
  while (Date.now() < deadline) {
    lines = readFileSync(emits, "utf8").split("\n").filter((l) => l.startsWith(`${prefix} `));
    if (lines.length >= count) break;
    await sleep(25);
  }
  return lines.map((l) => l.slice(prefix.length + 1));
}

// ── Loading ────────────────────────────────────────────────────────────────
const def = mod.default;
check("2.x: default export is a definition with id atrium", typeof def === "object" && def.id === "atrium");
check("2.x: default export has setup(ctx)", typeof def.setup === "function");
check("1.x: default export carries server()", typeof def.server === "function");
check("1.x: AtriumPlugin export remains", typeof mod.AtriumPlugin === "function");
const v1Hooks = await def.server({}, {});
for (const key of ["event", "chat.message", "tool.execute.before", "tool.execute.after", "permission.ask"]) {
  check(`1.x: server() returns the ${key} hook`, typeof v1Hooks[key] === "function");
}
check("1.19: setup called with non-V2 context is a no-op", (await def.setup({ app: {} })) === undefined);
const markerPath = join(tmp, "adapter-state", "opencode2", "loaded", "test-pane.json");
check("loaded marker writes under adapter-state/opencode2/loaded/", existsSync(markerPath) && JSON.parse(readFileSync(markerPath, "utf8")).api === "v1");

// ── V2 setup against a fake context ────────────────────────────────────────
const registry = { tool: {}, shell: {}, session: {}, permission: {} };
const sub = { push: null };
const ctx = {
  app: { version: "2.5.1" },
  location: { directory: "/work" },
  tool: { hook: async (name, cb) => (registry.tool[name] = cb) },
  shell: { hook: async (name, cb) => (registry.shell[name] = cb) },
  session: { hook: async (name, cb) => (registry.session[name] = cb) },
  permission: { hook: async (name, cb) => (registry.permission[name] = cb) },
  event: {
    subscribe: ({ signal }) => ({
      async *[Symbol.asyncIterator]() {
        const queue = [];
        let wake = null;
        sub.push = (e) => {
          queue.push(e);
          wake?.();
        };
        signal.addEventListener("abort", () => wake?.());
        while (!signal.aborted) {
          if (queue.length) yield queue.shift();
          else await new Promise((r) => (wake = r));
        }
      },
    }),
  },
};
const cleanup = await def.setup(ctx);
check("2.x: setup registers tool.execute.before/after", registry.tool["execute.before"] && registry.tool["execute.after"]);
check("2.x: setup registers shell.create.before", Boolean(registry.shell["create.before"]));
check("2.x: setup registers prompt and context session hooks", registry.session.prompt && registry.session.context);
check("2.x: setup registers permission.evaluate", Boolean(registry.permission.evaluate));
check("2.x: setup returns cleanup function", typeof cleanup === "function");
check("2.x: setup updates loaded marker with api v2 and version 2.5.1", JSON.parse(readFileSync(markerPath, "utf8")).api === "v2" && JSON.parse(readFileSync(markerPath, "utf8")).opencodeVersion === "2.5.1");

// ── Guard ──────────────────────────────────────────────────────────────────
async function guarded(tool, input) {
  try {
    await registry.tool["execute.before"]({ tool, input, sessionID: "ses_a", codemode: false });
    return "allowed";
  } catch (e) {
    return String(e.message);
  }
}
check("guard: 2.x shell tool is refused", (await guarded("shell", { command: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: Code Mode nested MCP call is refused", (await guarded("probe_run_shell", { command: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: cmd input is refused", (await guarded("exec_command", { cmd: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: harmless command passes", (await guarded("shell", { command: "echo hi" })) === "allowed");
const before = readFileSync(guards, "utf8").split("\n").filter(Boolean).length;
check("guard: tool input without command asks nothing", (await guarded("read", { path: "/etc/hosts" })) === "allowed" && readFileSync(guards, "utf8").split("\n").filter(Boolean).length === before);

let shellRefused = "allowed";
try {
  await registry.shell["create.before"]({ command: "rm -r ~/y atrium-canary", cwd: "/work", timeout: 1, shell: "zsh", env: {} });
} catch (e) {
  shellRefused = e.message;
}
check("guard: shell.create.before refuses too", shellRefused === "refused by the guard");

const stateEnv = async (real) => {
  if (real === undefined) delete process.env.ATRIUM_OC2_REAL_XDG_STATE_HOME;
  else process.env.ATRIUM_OC2_REAL_XDG_STATE_HOME = real;
  const env = { XDG_STATE_HOME: "/private/launch-state", KEEP: "1" };
  await registry.shell["create.before"]({ command: "echo hi", cwd: "/work", timeout: 1, shell: "zsh", env });
  return env;
};
check("shell env: real XDG_STATE_HOME restored for child tools", (await stateEnv("/real/state")).XDG_STATE_HOME === "/real/state");
check("shell env: unset real state falls back to ~/.local/state", (await stateEnv("")).XDG_STATE_HOME === join(homedir(), ".local", "state"));
check("shell env: untouched when launched without the wrapper", (await stateEnv(undefined)).XDG_STATE_HOME === "/private/launch-state");
check("shell env: other vars preserved", (await stateEnv("/real/state")).KEEP === "1");
delete process.env.ATRIUM_OC2_REAL_XDG_STATE_HOME;

const lastCwd = () => /--cwd (\S+)/.exec(readFileSync(guards, "utf8").trim().split("\n").at(-1))[1];
await guarded("shell", { command: "echo a", workdir: "~" });
check("guard: ~ workdir expands to home", lastCwd() === homedir(), lastCwd());
await guarded("shell", { command: "echo b", workdir: "sub/dir" });
check("guard: relative workdir resolves against plugin directory", lastCwd() === "/work/sub/dir", lastCwd());

check("guard: unreadable answer fails open and marks degraded", (await guarded("shell", { command: "echo atrium-garbage" })) === "allowed" && JSON.parse(readFileSync(markerPath, "utf8")).guard === "degraded");

// ── Activity & adapter routing ─────────────────────────────────────────────
const PARENT = "ses_parent";
const CHILD = "ses_child";
await registry.session.prompt({ sessionID: PARENT, messageID: "m1", prompt: { text: "go" }, metadata: {}, delivery: "steer" });
check("activity: prompt emits session-start", (await emitted("session-start"))[0] === `${PARENT}||||false`);
check("activity: prompt emits user-prompt-submit", (await emitted("user-prompt-submit"))[0] === `${PARENT}|go|||false`);
await registry.tool["execute.before"]({ tool: "read", input: { path: "/a" }, sessionID: CHILD });
sub.push({ type: "session.text.ended", data: { sessionID: PARENT, text: "all done", ordinal: 0 } });
sub.push({ type: "session.execution.succeeded", data: { sessionID: PARENT } });
check("activity: stop carries parent session and assistant text", (await emitted("stop"))[0] === `${PARENT}|||all done|false`);
const adapters = readFileSync(adaptersLog, "utf8").trim().split("\n").filter(Boolean);
check("activity: emits route to --adapter opencode2", adapters.length > 0 && adapters.every((a) => a === "opencode2"), adapters.join(","));

cleanup();

// Marker pruning preserves live markers
const dir2 = mkdtempSync(join(tmpdir(), "atrium-opencode2-v2b-"));
const loaded2 = join(dir2, "adapter-state", "opencode2", "loaded");
mkdirSync(loaded2, { recursive: true });
const oldMarker = join(loaded2, "old-pane.json");
const oldLiveMarker = join(loaded2, "old-live-pane.json");
writeFileSync(oldMarker, JSON.stringify({ pid: 999999 }));
writeFileSync(oldLiveMarker, JSON.stringify({ pid: process.pid }));
const longAgo = new Date(Date.now() - 20 * 86_400_000);
utimesSync(oldMarker, longAgo, longAgo);
utimesSync(oldLiveMarker, longAgo, longAgo);
process.env.ATRIUM_DATA_DIR = dir2;
process.env.ATRIUM_PANE_ID = "pane-two";
const copyDir = mkdtempSync(join(tmpdir(), "atrium-opencode2-copy-"));
const copy2 = join(copyDir, "atrium2.mjs");
copyFileSync(join(here, "../../plugin/atrium.js"), copy2);
const mod2 = await import(pathToFileURL(copy2).href);
await mod2.default.setup(ctx);
check("prune drops dead old marker and keeps live old marker", !existsSync(oldMarker) && existsSync(oldLiveMarker));
rmSync(dir2, { recursive: true, force: true });
rmSync(copyDir, { recursive: true, force: true });
rmSync(tmp, { recursive: true, force: true });

let failed = 0;
for (const c of cases) {
  if (c.ok) console.log(`ok  - ${c.name}`);
  else {
    failed += 1;
    console.log(`FAIL - ${c.name}${c.detail ? `\n       ${c.detail}` : ""}`);
  }
}
console.log(`${cases.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
