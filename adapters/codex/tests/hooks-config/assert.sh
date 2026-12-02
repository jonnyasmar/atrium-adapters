#!/usr/bin/env bash
set -euo pipefail

ADAPTER_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
HOOKS_SH="$ADAPTER_DIR/hooks.sh"
REAL_CODEX_BIN="$(command -v codex || true)"
TEST_HOME="$(mktemp -d /tmp/atrium-codex-hooks.XXXXXX)"
TEST_HOME="$(cd "$TEST_HOME" && pwd -P)"
trap 'rm -rf "$TEST_HOME"' EXIT

mkdir -p "$TEST_HOME/.codex" "$TEST_HOME/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_HOME/bin/codex"
chmod +x "$TEST_HOME/bin/codex"

printf '%s\n' \
  '[features]' \
  'hooks = false' \
  'shell_tool = true' \
  '' \
  '[projects."/tmp/example"]' \
  'trust_level = "trusted"' \
  '' \
  '[features]' \
  'hooks = true' \
  'shell_tool = false' \
  'web_search = true' \
  > "$TEST_HOME/.codex/config.toml"
printf '{}\n' > "$TEST_HOME/.codex/hooks.json"

pids=()
for index in 1 2 3 4; do
  HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" \
    "$HOOKS_SH" install > "$TEST_HOME/install-$index.out" 2> "$TEST_HOME/install-$index.err" &
  pids+=("$!")
done

for pid in "${pids[@]}"; do
  wait "$pid"
done

CONFIG_TOML="$TEST_HOME/.codex/config.toml"
HOOKS_JSON="$TEST_HOME/.codex/hooks.json"

feature_count="$(awk '$0 == "[features]" { count++ } END { print count + 0 }' "$CONFIG_TOML")"
[ "$feature_count" -eq 1 ] || {
  echo "expected one [features] table after concurrent installs, found $feature_count" >&2
  exit 1
}

hook_count="$(grep -cE '^[[:space:]]*hooks[[:space:]]*=[[:space:]]*true[[:space:]]*$' "$CONFIG_TOML" || true)"
[ "$hook_count" -eq 1 ] || {
  echo "expected one enabled hooks flag after concurrent installs, found $hook_count" >&2
  exit 1
}

[ "$(grep -c '^shell_tool = ' "$CONFIG_TOML" || true)" -eq 1 ]
grep -q '^web_search = true$' "$CONFIG_TOML"
grep -q '^\[projects."/tmp/example"\]$' "$CONFIG_TOML"
jq -e '.hooks.SessionStart and .hooks.SessionEnd and .hooks.SubagentStart and .hooks.SubagentStop' "$HOOKS_JSON" >/dev/null
jq -e '[.hooks.SessionEnd[]?.hooks[]?.timeout] | length > 0 and all(. == 3)' "$HOOKS_JSON" >/dev/null

for label in session_end subagent_start subagent_stop; do
  grep -q "hooks.json:${label}:0:0" "$CONFIG_TOML" || {
    echo "expected hooks.state entry for ${label} after install" >&2
    exit 1
  }
done

# ATR-2626: an atrium Codex account home links hooks.json and config.toml to
# ~/.codex. Codex keys trust by the account home's own path, so install must
# trust the hooks there too; a deleted home's entries go, other entries stay.
ACCOUNT_HOME="$TEST_HOME/.atrium/codex-accounts/acct/home"
mkdir -p "$ACCOUNT_HOME"
ln -s "$TEST_HOME/.codex/hooks.json" "$ACCOUNT_HOME/hooks.json"
ln -s "$TEST_HOME/.codex/config.toml" "$ACCOUNT_HOME/config.toml"
owned_stop_hash="$(jq -r ' .definitions[] | select(.event == "Stop") | .hash' "$ADAPTER_DIR/hook-definitions.json")"
cat >> "$CONFIG_TOML" <<EOF

[hooks.state."/proj/.codex/hooks.json:stop:0:0"]
enabled = true
trusted_hash = "sha256:user-reviewed"

[hooks.state."$TEST_HOME/.atrium/codex-accounts/deleted/home/hooks.json:stop:0:0"]
enabled = true
trusted_hash = "$owned_stop_hash"
EOF
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
[ -L "$ACCOUNT_HOME/config.toml" ] || { echo "install replaced the account home's config link" >&2; exit 1; }
for label in pre_tool_use session_start stop; do
  grep -qF "[hooks.state.\"$ACCOUNT_HOME/hooks.json:${label}:0:0\"]" "$CONFIG_TOML" || {
    echo "expected account-home hooks.state entry for ${label}" >&2
    exit 1
  }
done
grep -qF 'sha256:user-reviewed' "$CONFIG_TOML" || { echo "install dropped an unrelated trust entry" >&2; exit 1; }
if grep -qF "$TEST_HOME/.atrium/codex-accounts/deleted/home/hooks.json:stop:0:0" "$CONFIG_TOML"; then
  echo "install kept a deleted account home's trust entries" >&2
  exit 1
fi
guard_matcher="$(jq -r '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | test("guard check"))) | .matcher] | first' "$HOOKS_JSON")"
[ "$guard_matcher" = ".*" ] || { echo "guard matcher is '$guard_matcher', expected every tool" >&2; exit 1; }
if jq -e '[.hooks.PreToolUse[].hooks[].command | select(test("guard check"))] | any(test("ATRIUM_PANE_ID"))' "$HOOKS_JSON" >/dev/null; then
  echo "guard must not require ATRIUM_PANE_ID (shared app-server strips it)" >&2
  exit 1
fi

codex_hooks_list() {
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"atrium-adapter-test","version":"0.1.0"},"capabilities":{"experimentalApi":true,"requestAttestation":false,"mcpServerOpenaiFormElicitation":true,"optOutNotificationMethods":null}}}'
    jq -nc --arg cwd "$TEST_HOME" \
      '{jsonrpc:"2.0",id:2,method:"hooks/list",params:{cwds:[$cwd]}}'
    sleep 0.5
  } | HOME="$TEST_HOME" CODEX_HOME="$1" "$REAL_CODEX_BIN" app-server --listen stdio:// 2>/dev/null
}

if [ -n "$REAL_CODEX_BIN" ]; then
  account_result="$(codex_hooks_list "$ACCOUNT_HOME" | jq -c 'select(.id == 2) | .result')"
  jq -e '
    [.data[]?.hooks[]? | select(.sourcePath | endswith("/hooks.json"))] as $hooks
    | ($hooks | length) > 0 and ($hooks | all(.trustStatus == "trusted"))
  ' <<< "$account_result" >/dev/null || {
    jq -r '[.data[]?.hooks[]? | select(.trustStatus != "trusted") | "\(.key): \(.trustStatus)"] | "real Codex: account home hooks not trusted: \(join(", "))"' <<< "$account_result" >&2
    exit 1
  }
fi

if [ -n "$REAL_CODEX_BIN" ]; then
  rpc_output="$({
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"atrium-adapter-test","version":"0.1.0"},"capabilities":{"experimentalApi":true,"requestAttestation":false,"mcpServerOpenaiFormElicitation":true,"optOutNotificationMethods":null}}}'
    jq -nc --arg cwd "$TEST_HOME" \
      '{jsonrpc:"2.0",id:2,method:"hooks/list",params:{cwds:[$cwd]}}'
    sleep 0.5
  } | HOME="$TEST_HOME" CODEX_HOME="$TEST_HOME/.codex" \
    "$REAL_CODEX_BIN" app-server --listen stdio:// 2>/dev/null)"
  hook_result="$(jq -c 'select(.id == 2) | .result' <<< "$rpc_output")"
  [ -n "$hook_result" ] || {
    echo "real Codex app-server did not return hooks/list" >&2
    exit 1
  }
  jq -e '
    [.data[]?.hooks[]? | select(.sourcePath | endswith("/hooks.json"))] as $hooks
    | ($hooks | length) > 0
      and ($hooks | all(.trustStatus == "trusted"))
  ' <<< "$hook_result" >/dev/null || {
    jq -r '
      [.data[]?.hooks[]?
        | select(.sourcePath | endswith("/hooks.json"))
        | select(.trustStatus != "trusted")
        | "\(.eventName): \(.trustStatus)"]
      | "real Codex rejected auto-trust: \(join(", "))"
    ' <<< "$hook_result" >&2
    exit 1
  }
fi

# A preserved user hook is not an atrium definition, on either home.
jq '.hooks.Stop += [{hooks:[{type:"command",command:"echo user-owned-unreviewed-hook",timeout:5}]}]' "$HOOKS_JSON" > "$TEST_HOME/with-user.json"
cp "$TEST_HOME/with-user.json" "$HOOKS_JSON"
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
user_group="$(jq -r '.hooks.Stop | to_entries[] | select(any(.value.hooks[]; .command == "echo user-owned-unreviewed-hook")) | .key' "$HOOKS_JSON")"
if grep -qF "$ACCOUNT_HOME/hooks.json:stop:${user_group}:0" "$CONFIG_TOML" || grep -qF "$HOOKS_JSON:stop:${user_group}:0" "$CONFIG_TOML"; then
  echo "installer granted trust to a preserved user hook" >&2
  exit 1
fi
jq -e '[.hooks.Stop[].hooks[].command] | any(. == "echo user-owned-unreviewed-hook")' "$HOOKS_JSON" >/dev/null
if [ -n "$REAL_CODEX_BIN" ]; then
  result="$(codex_hooks_list "$ACCOUNT_HOME" | jq -c 'select(.id == 2) | .result')"
  jq -e '[.data[].hooks[] | select(.command == "echo user-owned-unreviewed-hook")] | length == 1 and all(.trustStatus == "untrusted")' <<< "$result" >/dev/null
fi

# The user's own review on each home survives; it is never copied to another.
user_hash="sha256:reviewed-user-fixture"
if [ -n "$REAL_CODEX_BIN" ]; then
  user_hash="$(codex_hooks_list "$ACCOUNT_HOME" | jq -r 'select(.id == 2) | .result.data[].hooks[] | select(.command == "echo user-owned-unreviewed-hook") | .currentHash')"
fi
for target in "$HOOKS_JSON" "$ACCOUNT_HOME/hooks.json"; do
  cat >> "$CONFIG_TOML" <<EOF

[hooks.state."${target}:stop:${user_group}:0"]
enabled = true
trusted_hash = "$user_hash"
EOF
done
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
[ "$(grep -cF "$user_hash" "$CONFIG_TOML")" = 2 ] || { echo "user trust was removed" >&2; exit 1; }
if [ -n "$REAL_CODEX_BIN" ]; then
  for target in "$ACCOUNT_HOME" "$TEST_HOME/.codex"; do
    codex_hooks_list "$target" | jq -e 'select(.id == 2) | [.result.data[].hooks[] | select(.command == "echo user-owned-unreviewed-hook")] | length == 1 and all(.trustStatus == "trusted")' >/dev/null
  done
fi

# Move the guard by adding a user hook. Its disable follows its trusted hash.
guard_index="$(jq -r '.hooks.PreToolUse | to_entries[] | select(.value.hooks[0].command | test("guard check")) | .key' "$HOOKS_JSON")"
python3 - "$CONFIG_TOML" "$HOOKS_JSON:pre_tool_use:${guard_index}:0" "$ACCOUNT_HOME/hooks.json:pre_tool_use:${guard_index}:0" <<'PYTEST'
import sys, re
from pathlib import Path
p = Path(sys.argv[1]); text = p.read_text()
for key in sys.argv[2:]:
    header = '[hooks.state."%s"]\nenabled = true' % key
    assert header in text
    text = text.replace(header, '[hooks.state."%s"]\nenabled = false' % key)
    if key == sys.argv[2]:
        text = re.sub(r'(\[hooks.state."' + re.escape(key) + r'"\]\nenabled = false\n)trusted_hash = [^\n]*\n', r'\1', text)
p.write_text(text)
PYTEST
jq '.hooks.PreToolUse += [{matcher:".*",hooks:[{type:"command",command:"echo user-before-guard",timeout:5}]}]' "$HOOKS_JSON" > "$TEST_HOME/moved.json"
cp "$TEST_HOME/moved.json" "$HOOKS_JSON"
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
python3 - "$CONFIG_TOML" "$HOOKS_JSON" "$ACCOUNT_HOME/hooks.json" "$ADAPTER_DIR/hook-definitions.json" <<'PYTEST'
import json, sys, re
from pathlib import Path
text = Path(sys.argv[1]).read_text()
hooks = json.loads(Path(sys.argv[2]).read_text())['hooks']['PreToolUse']
for target in sys.argv[2:4]:
    for index, group in enumerate(hooks):
        command = group['hooks'][0]['command']
        key = '%s:pre_tool_use:%s:0' % (target, index)
        section = re.search(r'\[hooks.state."' + re.escape(key) + r'"\]\n([^[]*)', text)
        if 'guard check' in command:
            assert section and 'enabled = false' in section[1], 'guard was re-enabled'
        elif 'ATRIUM_HOOK_MARKER=' in command:
            assert section and 'enabled = true' in section[1], 'disable moved to another definition'
PYTEST
if [ -n "$REAL_CODEX_BIN" ]; then
  for target in "$ACCOUNT_HOME" "$TEST_HOME/.codex"; do
    codex_hooks_list "$target" | jq -e 'select(.id == 2) | [.result.data[].hooks[] | select(.command | test("guard check"))] | length == 1 and all(.enabled == false)' >/dev/null
  done
fi

# A generation upgrade changes command bytes and hashes, but keeps a disable.
guard_index="$(jq -r '.hooks.PreToolUse | to_entries[] | select(.value.hooks[0].command | test("guard check")) | .key' "$HOOKS_JSON")"
jq --argjson gi "$guard_index" '.hooks.PreToolUse[$gi].hooks[0].command |= sub("--adapter codex"; "--adapter codex --previous-generation")' "$HOOKS_JSON" > "$TEST_HOME/old-generation.json"
cp "$TEST_HOME/old-generation.json" "$HOOKS_JSON"
python3 - "$CONFIG_TOML" "$HOOKS_JSON:pre_tool_use:${guard_index}:0" "$ACCOUNT_HOME/hooks.json:pre_tool_use:${guard_index}:0" <<'PYTEST'
import re, sys
from pathlib import Path
p = Path(sys.argv[1]); text = p.read_text()
for key in sys.argv[2:]:
    pattern = r'(\[hooks.state."' + re.escape(key) + r'"\]\nenabled = false\n)trusted_hash = [^\n]*'
    text, count = re.subn(pattern, r'\1trusted_hash = "sha256:previous-generation-guard"', text)
    assert count == 1
p.write_text(text)
PYTEST
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
if [ -n "$REAL_CODEX_BIN" ]; then
  for target in "$ACCOUNT_HOME" "$TEST_HOME/.codex"; do
    codex_hooks_list "$target" | jq -e 'select(.id == 2) | [.result.data[].hooks[] | select(.command | test("guard check"))] | length == 1 and all(.enabled == false and .trustStatus == "trusted")' >/dev/null
  done
fi

# A dead process's lock heals on install; a fresh ownerless one cannot be stolen.
trust_lock="$CONFIG_TOML.atrium-trust-lock"
mkdir "$trust_lock"
printf '%s\n' '{"pid":2147483647,"startTime":"dead","nonce":"abandoned","createdAt":0}' > "$trust_lock/owner.json"
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
[ ! -e "$trust_lock" ]
mkdir "$trust_lock"
if HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install > "$TEST_HOME/locked.out" 2> "$TEST_HOME/locked.err"; then
  echo "installer stole a fresh unpublished lock" >&2; exit 1
fi
grep -qF 'guard unverified' "$TEST_HOME/locked.err"
rmdir "$trust_lock"

printf '999999\n' > "$TEST_HOME/.codex/.atrium-hooks.lock"
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" install >/dev/null
[ ! -e "$TEST_HOME/.codex/.atrium-hooks.lock" ]

if find "$TEST_HOME/.codex" -maxdepth 1 -name '*.atrium-tmp.*' -print -quit | grep -q .; then
  echo "temporary Codex config files were left behind" >&2
  exit 1
fi

guard_index="$(jq -r '.hooks.PreToolUse | to_entries[] | select(.value.hooks[0].command | test("guard check")) | .key' "$HOOKS_JSON")"
HOME="$TEST_HOME" PATH="$TEST_HOME/bin:$PATH" "$HOOKS_SH" uninstall >/dev/null
[ "$(grep -cF "$user_hash" "$CONFIG_TOML")" = 2 ] || { echo "uninstall removed user trust" >&2; exit 1; }
for target in "$HOOKS_JSON" "$ACCOUNT_HOME/hooks.json"; do
  if grep -qF "${target}:pre_tool_use:${guard_index}:0" "$CONFIG_TOML"; then
    echo "uninstall retained the owned guard disable" >&2; exit 1
  fi
done
jq --argjson gi "$guard_index" '.hooks.PreToolUse = [range(0; $gi + 1) | {matcher:"Bash",hooks:[{type:"command",command:("echo user-after-uninstall-\(.)")}]}]' "$HOOKS_JSON" > "$TEST_HOME/user-after-uninstall.json"
cp "$TEST_HOME/user-after-uninstall.json" "$HOOKS_JSON"
python3 - "$CONFIG_TOML" <<'PYTEST'
import sys
from pathlib import Path
p = Path(sys.argv[1]); p.write_text(p.read_text().replace('hooks = false', 'hooks = true'))
PYTEST
if [ -n "$REAL_CODEX_BIN" ]; then
  for target in "$ACCOUNT_HOME" "$TEST_HOME/.codex"; do
    codex_hooks_list "$target" | jq -e --argjson count "$((guard_index + 1))" 'select(.id == 2) | [.result.data[].hooks[] | select(.command | startswith("echo user-after-uninstall-"))] | length == $count and all(.enabled == true and .trustStatus == "untrusted")' >/dev/null
  done
fi
echo "[PASS] concurrent installs, owner recovery, user trust and definition-bound disables"
