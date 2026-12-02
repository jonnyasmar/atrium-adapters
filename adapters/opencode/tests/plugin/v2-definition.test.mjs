// v2-definition.test.mjs — the plugin loads under both OpenCode plugin APIs.
//   1.x calls `server()` (or the AtriumPlugin function on releases before
//   1.18.29); 2.x reads the default export's `id` + `setup(ctx)` and rejects a
//   V1 function with "Plugin must export a default definition with an id and an
//   effect or setup function". This runs the real module against a stubbed atrium
//   CLI and a fake V2 context that records the hooks setup registers, then fires
//   them the way 2.4.3 does (event shapes captured from a live 2.4.3 run).
//   node <this file>
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), "atrium-opencode-v2-"));
const emits = join(tmp, "emits.log");
const guards = join(tmp, "guards.log");
const cli = join(tmp, "atrium");
writeFileSync(emits, "");
writeFileSync(guards, "");
writeFileSync(
  cli,
  `#!/usr/bin/env bash
if [ "$1" = hook ] && [ "$2" = emit ]; then
  payload="$(cat)"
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
check("2.x: default export is a definition with an id", typeof def === "object" && def.id === "atrium");
check("2.x: default export has setup(ctx)", typeof def.setup === "function");
check("1.x (>=1.18.29): default export carries server()", typeof def.server === "function");
check("1.x (older): the AtriumPlugin function export remains", typeof mod.AtriumPlugin === "function");
const v1Hooks = await def.server({}, {});
for (const key of ["event", "chat.message", "tool.execute.before", "tool.execute.after", "permission.ask"]) {
  check(`1.x: server() returns the ${key} hook`, typeof v1Hooks[key] === "function");
}
check("1.19: setup called with a context lacking V2 domains is a harmless no-op", (await def.setup({ app: {} })) === undefined);
const markerPath = join(tmp, "adapter-state", "opencode", "loaded", "test-pane.json");
check("1.x: loading writes the loaded marker with api v1", existsSync(markerPath) && JSON.parse(readFileSync(markerPath, "utf8")).api === "v1");

// ── V2 setup against a fake context ────────────────────────────────────────
const registry = { tool: {}, shell: {}, session: {}, permission: {} };
const sub = { push: null };
const ctx = {
  app: { version: "2.4.3" },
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
check("2.x: setup registers the prompt and context session hooks", registry.session.prompt && registry.session.context);
check("2.x: setup registers permission.evaluate", Boolean(registry.permission.evaluate));
check("2.x: setup returns a cleanup function", typeof cleanup === "function");
check("2.x: setup writes the loaded marker with api v2 and the version", JSON.parse(readFileSync(markerPath, "utf8")).api === "v2" && JSON.parse(readFileSync(markerPath, "utf8")).opencodeVersion === "2.4.3");

// ── The guard, by payload ──────────────────────────────────────────────────
async function guarded(tool, input) {
  try {
    await registry.tool["execute.before"]({ tool, input, sessionID: "ses_a", codemode: false });
    return "allowed";
  } catch (e) {
    return String(e.message);
  }
}
check("guard: the 2.x `shell` tool is refused", (await guarded("shell", { command: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: a code-mode nested MCP call is refused", (await guarded("probe_run_shell", { command: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: a `cmd` input is refused", (await guarded("exec_command", { cmd: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: a harmless `command` cannot shield a catastrophic `cmd`", (await guarded("x", { command: "echo hi", cmd: "rm -r ~/x atrium-canary" })) === "refused by the guard");
check("guard: an argv array is joined and checked", (await guarded("x", { command: ["rm", "-r", "~/x", "atrium-canary"] })) === "refused by the guard");
check("guard: a harmless command passes", (await guarded("shell", { command: "echo hi" })) === "allowed");
const before = readFileSync(guards, "utf8").split("\n").filter(Boolean).length;
check("guard: a tool input without a command asks nothing", (await guarded("read", { filePath: "/etc/hosts" })) === "allowed" && readFileSync(guards, "utf8").split("\n").filter(Boolean).length === before);
let shellRefused = "allowed";
try {
  await registry.shell["create.before"]({ command: "rm -r ~/y atrium-canary", cwd: "/work", timeout: 1, shell: "zsh", env: {} });
} catch (e) {
  shellRefused = e.message;
}
check("guard: shell.create.before refuses too", shellRefused === "refused by the guard");
const callsFor = readFileSync(guards, "utf8").split("\n").filter((l) => l.includes("rm -r ~/x atrium-canary")).length;
check("guard: no verdict is reused (a script's contents can change between calls)", callsFor >= 3, `asked ${callsFor}x`);

// cwd: the guard allows a relative cwd it cannot judge, so the plugin resolves it.
const lastCwd = () => /--cwd (\S+)/.exec(readFileSync(guards, "utf8").trim().split("\n").at(-1))[1];
await guarded("shell", { command: "echo a", workdir: "~" });
check("guard: a `~` workdir is expanded to the home folder", lastCwd() === homedir(), lastCwd());
await guarded("shell", { command: "echo b", workdir: "~/proj" });
check("guard: a `~/x` workdir is expanded", lastCwd() === join(homedir(), "proj"), lastCwd());
await guarded("shell", { command: "echo c", workdir: "sub/dir" });
check("guard: a relative workdir resolves against the plugin's directory", lastCwd() === "/work/sub/dir", lastCwd());
await guarded("shell", { command: "echo d" });
check("guard: no workdir uses the plugin's directory", lastCwd() === "/work", lastCwd());

await guarded("shell", { command: "echo e", workdir: "~\\winproj" });
check(
  "guard: `~\\x` is the home folder only on Windows; elsewhere it is a literal relative name",
  process.platform === "win32"
    ? lastCwd() === join(homedir(), "winproj")
    : lastCwd() === "/work/~\\winproj",
  lastCwd(),
);

// argv keeps its word boundaries when joined.
await guarded("x", { command: ["bash", "-c", "rm -rf ~"] });
check("guard: an argv array is POSIX-quoted, so `bash -c 'rm -rf ~'` keeps its shape", readFileSync(guards, "utf8").includes("--command bash -c 'rm -rf ~' --cwd"));

// Fail-open stays, but it is logged and the marker says so.
check("guard: before any failure the marker is not degraded", JSON.parse(readFileSync(markerPath, "utf8")).guard === undefined);
check("guard: an unreadable answer allows", (await guarded("shell", { command: "echo atrium-garbage" })) === "allowed");
const degraded = JSON.parse(readFileSync(markerPath, "utf8"));
check("guard: a failed check marks the pane's marker degraded", degraded.guard === "degraded" && degraded.api === "v2", JSON.stringify(degraded));
check("guard: the reason says it failed open at least once, with the first failure's time", /failed open at least once/.test(degraded.guardReason) && !Number.isNaN(Date.parse(degraded.guardFirstFailedAt)), JSON.stringify(degraded));
await sleep(20);
await guarded("shell", { command: "echo atrium-garbage again" });
check("guard: a later failure keeps the first failure's time", JSON.parse(readFileSync(markerPath, "utf8")).guardFirstFailedAt === degraded.guardFirstFailedAt);
check("guard: the failure is logged even with debug off", readFileSync(process.env.ATRIUM_PLUGIN_LOG, "utf8").includes("guard unavailable (allowed)"));

// ── Activity, tagged with the session each event names ─────────────────────
const PARENT = "ses_parent";
const CHILD = "ses_child";
await registry.session.prompt({ sessionID: PARENT, messageID: "m1", prompt: { text: "go" }, metadata: {}, delivery: "steer" });
check("activity: a prompt emits session-start for its session", (await emitted("session-start"))[0] === `${PARENT}||||false`);
check("activity: a prompt emits user-prompt-submit with its text", (await emitted("user-prompt-submit"))[0] === `${PARENT}|go|||false`);
await registry.tool["execute.before"]({ tool: "read", input: { filePath: "/a" }, sessionID: CHILD });
await emitted("pre-tool-use", 99, 1500); // all of the above guard cases above plus this one
check("activity: a child session's tool call is tagged with the child", (await emitted("pre-tool-use", 99, 1500)).some((l) => l.startsWith(`${CHILD}||read||`)));
sub.push({ type: "session.text.ended", data: { sessionID: PARENT, text: "all done", ordinal: 0 } });
sub.push({ type: "session.execution.succeeded", data: { sessionID: PARENT } });
check("activity: a parent's stop is tagged with the parent, carrying its text", (await emitted("stop"))[0] === `${PARENT}|||all done|false`);
sub.push({ type: "session.execution.failed", data: { sessionID: CHILD } });
check("activity: a failed child's stop is tagged with the child and marked error", (await emitted("stop", 2))[1] === `${CHILD}||||true`);
await registry.permission.evaluate({ sessionID: PARENT, action: "shell", resources: ["ls"], effect: "allow" });
await registry.permission.evaluate({ sessionID: CHILD, action: "shell", resources: ["ls"], effect: "ask" });
const asks = await emitted("permission-request");
check("activity: only an `ask` decision is a permission request, tagged with its session", asks.length === 1 && asks[0].startsWith(`${CHILD}|`));
sub.push({ type: "session.deleted", data: { sessionID: CHILD } });
check("activity: session.deleted emits session-end for that session", (await emitted("session-end"))[0].startsWith(`${CHILD}|`));

// ── Context injection ──────────────────────────────────────────────────────
const system = [];
await registry.session.context({ sessionID: PARENT, agent: "build", system, messages: [], options: {}, tools: {}, model: { providerID: "p", id: "m" } });
check("context: the context hook accepts a system array without throwing", Array.isArray(system));

cleanup();

// A registration that fails must not leave a marker, and loading prunes old ones.
const dir2 = mkdtempSync(join(tmpdir(), "atrium-opencode-v2b-"));
const loaded2 = join(dir2, "adapter-state", "opencode", "loaded");
mkdirSync(loaded2, { recursive: true });
const oldMarker = join(loaded2, "old-pane.json");
const freshMarker = join(loaded2, "fresh-pane.json");
const oldLiveMarker = join(loaded2, "old-live-pane.json");
writeFileSync(oldMarker, JSON.stringify({ pid: 999999 }));
writeFileSync(oldLiveMarker, JSON.stringify({ pid: process.pid }));
writeFileSync(freshMarker, "{}");
const longAgo = new Date(Date.now() - 20 * 86_400_000);
utimesSync(oldMarker, longAgo, longAgo);
utimesSync(oldLiveMarker, longAgo, longAgo);
process.env.ATRIUM_DATA_DIR = dir2;
process.env.ATRIUM_PANE_ID = "pane-two";
const copy2 = join(tmp2(), "atrium2.mjs");
function tmp2() {
  const d = mkdtempSync(join(tmpdir(), "atrium-opencode-copy-"));
  return d;
}
copyFileSync(join(here, "../../plugin/atrium.js"), copy2);
const mod2 = await import(pathToFileURL(copy2).href);
const failing = { ...ctx, session: { hook: async () => { throw new Error("registration refused"); } } };
let setupThrew = false;
try {
  await mod2.default.setup(failing);
} catch {
  setupThrew = true;
}
const marker2 = join(loaded2, "pane-two.json");
check("2.x: a failed registration rejects setup and writes no marker", setupThrew && !existsSync(marker2));
await mod2.default.setup(ctx);
check("2.x: a completed registration writes the marker", existsSync(marker2));
check("load prunes an old marker whose process is gone and keeps a fresh one", !existsSync(oldMarker) && existsSync(freshMarker));
check("load keeps an old marker whose process is still alive", existsSync(oldLiveMarker));
check("load leaves a stamp so the folder is not walked again within a day", existsSync(join(loaded2, ".pruned")));
rmSync(dir2, { recursive: true, force: true });
rmSync(dirname(copy2), { recursive: true, force: true });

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
