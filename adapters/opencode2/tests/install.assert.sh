#!/usr/bin/env bash
set -euo pipefail

# install.assert.sh — Post-install assertions for the opencode2 adapter.
# Verifies:
#   1. Directory plugin exists at ~/.config/opencode/plugins/atrium/index.js
#      (+ package.json) with the atrium marker, V2 definition, and atrium
#      field-name remaps (auto-discovered by OpenCode 2.x).
#   2. Shared opencode.json(c) does NOT register `file://.../plugins/atrium`
#      (which would cause OpenCode 1.x to load both atrium.js and atrium/).

PLUGIN_DIR="${HOME}/.config/opencode/plugins/atrium"
PLUGIN_FILE="${PLUGIN_DIR}/index.js"
PLUGIN_PKG="${PLUGIN_DIR}/package.json"
CONFIG_JSONC="${HOME}/.config/opencode/opencode.jsonc"
CONFIG_JSON="${HOME}/.config/opencode/opencode.json"

if [[ ! -f "$PLUGIN_FILE" ]]; then
  echo "install.assert: $PLUGIN_FILE does not exist" >&2
  exit 1
fi

if [[ ! -f "$PLUGIN_PKG" ]] || ! jq -e '.type == "module" and .main == "./index.js"' "$PLUGIN_PKG" >/dev/null 2>&1; then
  echo "install.assert: $PLUGIN_PKG missing or invalid" >&2
  exit 1
fi

if ! grep -q 'ATRIUM_HOOK_MARKER=atrium-runtime-hook' "$PLUGIN_FILE"; then
  echo "install.assert: $PLUGIN_FILE missing atrium marker" >&2
  exit 1
fi

if ! grep -q 'export const AtriumPlugin' "$PLUGIN_FILE"; then
  echo "install.assert: $PLUGIN_FILE missing 'export const AtriumPlugin'" >&2
  exit 1
fi

if ! grep -q 'export default' "$PLUGIN_FILE"; then
  echo "install.assert: $PLUGIN_FILE missing default export" >&2
  exit 1
fi

for hook in '"execute.before"' '"execute.after"' '"create.before"' '"prompt"' '"context"' '"evaluate"'; do
  if ! grep -q "$hook" "$PLUGIN_FILE"; then
    echo "install.assert: $PLUGIN_FILE missing V2 handler key $hook" >&2
    exit 1
  fi
done

for atrium_field in 'session_id' 'tool_name' 'tool_input' 'user_prompt' 'last_assistant_message'; do
  if ! grep -q "$atrium_field" "$PLUGIN_FILE"; then
    echo "install.assert: $PLUGIN_FILE missing atrium field remap: $atrium_field" >&2
    exit 1
  fi
done

plugin_uri="file://${PLUGIN_DIR}"
for cfg in "$CONFIG_JSONC" "$CONFIG_JSON"; do
  if [[ -f "$cfg" ]] && jq empty "$cfg" >/dev/null 2>&1; then
    if jq -e --arg p "$plugin_uri" '(.plugin // []) | index($p)' "$cfg" >/dev/null 2>&1; then
      echo "install.assert: $cfg must not register '${plugin_uri}' (2.x auto-discovers plugins/atrium/; registering it double-loads in 1.x)" >&2
      exit 1
    fi
  fi
done

ADAPTER_JSON="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/adapter.json"
if ! jq -e '.binary == "opencode2" and .chatTransport.capabilities.imageInput == true and .chatTransport.capabilities.planMode == true and .chatTransport.capabilities.setModel == true' "$ADAPTER_JSON" >/dev/null; then
  echo "install.assert: adapter.json missing required opencode2 binary or ACP capabilities" >&2
  exit 1
fi

exit 0
