#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/devin/config.json"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

[[ -f "$CONFIG_FILE" ]] || {
  echo "install.assert: missing $CONFIG_FILE" >&2
  exit 1
}

for event in SessionStart SessionEnd PreToolUse PostToolUse UserPromptSubmit Stop PermissionRequest PostCompaction; do
  jq -e --arg e "$event" '
    (.hooks[$e] // [])
    | map(.hooks[]?.command)
    | any(test("atrium-runtime-hook") and test("adapters/devin/devin-hook\\.sh"))
  ' "$CONFIG_FILE" >/dev/null || {
    echo "install.assert: missing atrium hook for $event" >&2
    exit 1
  }
done

# Commands must name no atrium instance.
if jq -r '[.hooks // {} | to_entries[] | .value[]?.hooks[]?.command] | .[]' "$CONFIG_FILE" \
  | grep -E '\.atrium-dev|/Users/.*/\.atrium/' >/dev/null 2>&1; then
  echo "install.assert: hook command bakes an atrium instance path" >&2
  exit 1
fi

grep -Fq 'ATRIUM_DATA_DIR' <<<"$(jq -r '[.hooks // {} | to_entries[] | .value[]?.hooks[]?.command] | .[]' "$CONFIG_FILE")"

jq -e '
  .chatTransport.kind == "acp"
  and .chatTransport.args == ["acp"]
  and .chatTransport.capabilities.resume == true
  and .chatTransport.capabilities.permissionCallback == true
  and .chatTransport.capabilities.setModel == true
  and .chatTransport.capabilities.contextUsage == true
' "$ADAPTER_DIR/adapter.json" >/dev/null

launch="$("$ADAPTER_DIR/build_launch_command.sh" \
  '{"model":"opus","permissionMode":"accept-edits","sandbox":true,"extraArgs":"--print"}')"
jq -e '.command == ["devin","--model","opus","--permission-mode","accept-edits","--sandbox","--print"]' \
  <<<"$launch" >/dev/null

yolo="$("$ADAPTER_DIR/build_launch_command.sh" '{"dangerouslySkipPermissions":true}')"
jq -e '.command == ["devin","--permission-mode","dangerous"]' <<<"$yolo" >/dev/null

resume="$("$ADAPTER_DIR/build_resume_command.sh" 'sess-abc' '{"model":"swe"}')"
jq -e '.command == ["devin","--resume","sess-abc","--model","swe"]' <<<"$resume" >/dev/null

for f in \
  "$ADAPTER_DIR/devin-hook.sh" \
  "$ADAPTER_DIR/normalize-hook-payload.sh" \
  "$ADAPTER_DIR/hooks.sh" \
  "$ADAPTER_DIR/inject-context.sh"; do
  [[ -x "$f" ]] || {
    echo "install.assert: $f missing or not executable" >&2
    exit 1
  }
done

grep -q 'hook emit' "$ADAPTER_DIR/devin-hook.sh"
grep -q -- '--pane-id "$ATRIUM_PANE_ID"' "$ADAPTER_DIR/devin-hook.sh"
grep -q 'ATRIUM_CHAT_SDK_HOOKS' "$ADAPTER_DIR/devin-hook.sh"

exit 0
