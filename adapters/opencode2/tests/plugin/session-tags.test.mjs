// session-tags.test.mjs — every emit is tagged with the session its event names.
import { chmodSync, copyFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), "atrium-opencode2-tags-"));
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

const plugin = join(tmp, "atrium.mjs");
copyFileSync(join(here, "../../plugin/atrium.js"), plugin);
const { AtriumPlugin } = await import(pathToFileURL(plugin).href);
const hooks = await AtriumPlugin({}, {});

const PARENT = "ses_parent";
const CHILD = "ses_child";
const cases = [];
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
await hooks["tool.execute.after"]({ sessionID: CHILD, tool: "read", args: {} }, { output: "" });
await waitForLines("post-tool-use");

await expectEmit(
  "a parent's session.error stops the parent, not the child",
  () => hooks.event({ event: { type: "session.error", properties: { sessionID: PARENT } } }),
  `stop ${PARENT}`,
);
await expectEmit(
  "session.deleted names the deleted session",
  () => hooks.event({ event: { type: "session.deleted", properties: { info: { id: PARENT } } } }),
  `session-end ${PARENT}`,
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
