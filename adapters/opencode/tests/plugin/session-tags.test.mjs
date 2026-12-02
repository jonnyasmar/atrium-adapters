// session-tags.test.mjs — every emit is tagged with the session its opencode
// event names, never the last session seen. A child session's tool calls move
// that, and atrium refuses a chat pane's events from a session it isn't
// running, so a parent's error Stop tagged with a child's id was dropped.
// Runs the real plugin against a stubbed atrium CLI: node <this file>.
import { chmodSync, copyFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), "atrium-opencode-plugin-"));
const log = join(tmp, "emits.log");
const cli = join(tmp, "atrium");
writeFileSync(log, "");
writeFileSync(
  cli,
  `#!/usr/bin/env bash
payload="$(cat)"
if [ "$1" = hook ] && [ "$2" = emit ]; then
  sid="$(printf '%s' "$payload" | jq -r '.session_id // "-"')"
  printf '%s %s\\n' "$3" "$sid" >>"${log}"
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
});
delete process.env.ATRIUM_CHAT_SDK_HOOKS;

// A copy with an .mjs name: the plugin is an ES module and the adapter
// directory has no package.json saying so.
const plugin = join(tmp, "atrium.mjs");
copyFileSync(join(here, "../../plugin/atrium.js"), plugin);
const { AtriumPlugin } = await import(pathToFileURL(plugin).href);
const hooks = await AtriumPlugin({}, {});

const PARENT = "ses_parent";
const CHILD = "ses_child";
const cases = [];
// Emits are fire-and-forget spawns, so lines land late and out of order:
// each case waits for a line of its own event, then reads only those.
async function waitForLines(event, count = 1) {
  const deadline = Date.now() + 5000;
  let lines = [];
  while (Date.now() < deadline) {
    lines = readFileSync(log, "utf8")
      .split("\n")
      .filter((line) => line.split(" ")[0] === event);
    if (lines.length >= count) break;
    await new Promise((r) => setTimeout(r, 25));
  }
  return lines;
}
async function expectEmit(name, fire, expected) {
  writeFileSync(log, "");
  await fire();
  const got = (await waitForLines(expected.split(" ")[0])).join("; ");
  cases.push({ name, ok: got === expected, got, expected });
}

await hooks["chat.message"]({ sessionID: PARENT }, { parts: [{ type: "text", text: "go" }] });
// The parent hands work to a child session; its tool call is the last seen.
await hooks["tool.execute.after"]({ sessionID: CHILD, tool: "read", args: {} }, { output: "" });
await waitForLines("post-tool-use");

await expectEmit(
  "a parent's session.error stops the parent, not the child",
  () => hooks.event({ event: { type: "session.error", properties: { sessionID: PARENT } } }),
  `stop ${PARENT}`,
);
await expectEmit(
  "a parent's permission.ask is the parent's",
  () => hooks["permission.ask"]({ sessionID: PARENT, type: "bash" }, {}),
  `permission-request ${PARENT}`,
);
await expectEmit(
  "session.deleted names the deleted session",
  () => hooks.event({ event: { type: "session.deleted", properties: { info: { id: PARENT } } } }),
  `session-end ${PARENT}`,
);
await expectEmit(
  "a session.error naming no session goes untagged",
  () => hooks.event({ event: { type: "session.error", properties: {} } }),
  "stop -",
);
await expectEmit(
  "session.idle still names its session",
  () => hooks.event({ event: { type: "session.idle", properties: { sessionID: CHILD } } }),
  `stop ${CHILD}`,
);

rmSync(tmp, { recursive: true, force: true });
let failed = 0;
for (const c of cases) {
  if (c.ok) console.log(`ok  - ${c.name}`);
  else {
    failed += 1;
    console.log(`FAIL - ${c.name}\n       expected: ${c.expected}\n       got:      ${c.got}`);
  }
}
console.log(`${cases.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
