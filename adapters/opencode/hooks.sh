#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage OpenCode hook installation for atrium.
#
# OpenCode has no JSON-based hook config — its plugin system is JS/TS only.
# Install:
#   1. Drop the bundled plugin file at ~/.config/opencode/plugins/atrium.js
#   2. Register its absolute path in ~/.config/opencode/opencode.jsonc
#      under the `plugin` array — empirically, opencode does NOT auto-
#      discover from plugins/ in practice; explicit registration is what
#      actually causes the plugin to load. Without it the file sits on
#      disk forever and atrium gets zero hook events.
#
# The opencode.jsonc edit uses jq, which strips comments. We only touch
# the file if it's plain JSON (no // or /* */ comments); JSONC with
# comments triggers a warning and skips registration (user must add
# manually).
#
# Subcommands: install, uninstall, status, pane-guard <pane-id>
# Output: JSON to stdout, diagnostics to stderr

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status|pane-guard <pane-id>>}"
PANE_ARG="${2:-}"
PLUGINS_DIR="${HOME}/.config/opencode/plugins"
PLUGIN_FILE="${PLUGINS_DIR}/atrium.js"
OPENCODE_CONFIG="${HOME}/.config/opencode/opencode.jsonc"
OPENCODE_CONFIG_JSON="${HOME}/.config/opencode/opencode.json"

ATRIUM_PLUGIN_MARKER='ATRIUM_HOOK_MARKER=atrium-runtime-hook'

ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_SOURCE="${ADAPTER_DIR}/plugin/atrium.js"

is_atrium_plugin() {
  [ -f "$1" ] && grep -q "$ATRIUM_PLUGIN_MARKER" "$1"
}

# Locate the active opencode config file (prefer .jsonc if present,
# else .json). Echoes the path or empty if neither exists.
locate_config() {
  if [ -f "$OPENCODE_CONFIG" ]; then
    echo "$OPENCODE_CONFIG"
  elif [ -f "$OPENCODE_CONFIG_JSON" ]; then
    echo "$OPENCODE_CONFIG_JSON"
  else
    echo ""
  fi
}

# Returns 0 if the file is unsafe for jq (JSONC with comments / trailing
# commas / other non-JSON), 1 if it parses as plain JSON. The real test
# is jq itself — regex-based comment detection misfires on URIs like
# `file:///path` (triple-slash trips a naive `//` check) and on `$schema`
# URLs (`https://...`). If jq can't parse it, we treat it as JSONC and
# leave it untouched, asking the user to register manually.
has_jsonc_comments() {
  [ -f "$1" ] || return 1
  ! jq empty "$1" >/dev/null 2>&1
}

ensure_config_file() {
  mkdir -p "$(dirname "$OPENCODE_CONFIG")"
  if [ ! -f "$OPENCODE_CONFIG" ] && [ ! -f "$OPENCODE_CONFIG_JSON" ]; then
    printf '{\n  "$schema": "https://opencode.ai/config.json"\n}\n' > "$OPENCODE_CONFIG_JSON"
  fi
}

register_plugin_in_config() {
  ensure_config_file
  local cfg
  cfg="$(locate_config)"
  if [ -z "$cfg" ]; then
    echo "register: no opencode config file found" >&2
    return 1
  fi

  if ! command -v jq &>/dev/null; then
    echo "register: jq required" >&2
    return 1
  fi

  # If the file is empty or unparseable (zero bytes from a prior aborted
  # install, scratch file, etc.) seed it with `{}` so jq has something
  # to merge into. Pre-existing JSON content stays untouched.
  if [ ! -s "$cfg" ] || ! jq empty "$cfg" >/dev/null 2>&1; then
    if has_jsonc_comments "$cfg" && [ -s "$cfg" ]; then
      # Non-empty but unparseable — likely real JSONC with comments. Bail
      # rather than clobber the user's config.
      echo "register: $cfg contains JSONC comments; skipping registration. Add this manually to your config:" >&2
      echo "  \"plugin\": [\"file://${PLUGIN_FILE}\"]" >&2
      return 0
    fi
    # Empty file → safe to seed.
    printf '{\n  "$schema": "https://opencode.ai/config.json"\n}\n' > "$cfg"
  fi

  # Append our plugin file:// URI to the `plugin` array if not present.
  # opencode resolves "file://<absolute>" reliably across platforms.
  local plugin_uri="file://${PLUGIN_FILE}"
  local tmp="${cfg}.atrium-tmp"
  jq --arg p "$plugin_uri" '
    .plugin = ((.plugin // []) | map(select(. != $p)) + [$p])
  ' "$cfg" > "$tmp"
  mv "$tmp" "$cfg"
}

unregister_plugin_from_config() {
  local cfg
  cfg="$(locate_config)"
  [ -z "$cfg" ] && return 0

  if has_jsonc_comments "$cfg"; then
    echo "unregister: $cfg contains JSONC comments; skipping. Remove this entry manually if present:" >&2
    echo "  \"file://${PLUGIN_FILE}\"" >&2
    return 0
  fi

  if ! command -v jq &>/dev/null; then
    return 0
  fi

  local plugin_uri="file://${PLUGIN_FILE}"
  local tmp="${cfg}.atrium-tmp"
  jq --arg p "$plugin_uri" '
    .plugin = ((.plugin // []) | map(select(. != $p))) |
    if (.plugin // []) | length == 0 then del(.plugin) else . end
  ' "$cfg" > "$tmp"
  mv "$tmp" "$cfg"
}

do_install() {
  if [ ! -f "$PLUGIN_SOURCE" ]; then
    echo "{\"error\": \"plugin template not found at ${PLUGIN_SOURCE}\"}" >&2
    exit 1
  fi

  mkdir -p "$PLUGINS_DIR"

  if [ -f "$PLUGIN_FILE" ] && ! is_atrium_plugin "$PLUGIN_FILE"; then
    echo "{\"error\": \"~/.config/opencode/plugins/atrium.js exists and was not created by atrium; refusing to overwrite\"}" >&2
    exit 1
  fi

  cp "$PLUGIN_SOURCE" "$PLUGIN_FILE"
  register_plugin_in_config

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  unregister_plugin_from_config
  if [ -f "$PLUGIN_FILE" ] && is_atrium_plugin "$PLUGIN_FILE"; then
    rm -f "$PLUGIN_FILE"
  fi
  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  local plugin_installed="false"
  local registered="false"

  if is_atrium_plugin "$PLUGIN_FILE"; then
    plugin_installed="true"
  fi

  local cfg
  cfg="$(locate_config)"
  if [ -n "$cfg" ] && ! has_jsonc_comments "$cfg" && command -v jq &>/dev/null; then
    local plugin_uri="file://${PLUGIN_FILE}"
    if jq -e --arg p "$plugin_uri" '(.plugin // []) | index($p)' "$cfg" >/dev/null 2>&1; then
      registered="true"
    fi
  fi

  # We consider the adapter installed only if BOTH the plugin file is
  # present AND opencode is registered to load it. File-only installs
  # silently do nothing.
  local installed="false"
  if [ "$plugin_installed" = "true" ] && [ "$registered" = "true" ]; then
    installed="true"
  fi

  # If the installed `opencode` binary on PATH is already 2.x, report it
  # plainly and point the user to the OpenCode 2 (opencode2) adapter.
  local bin version major reason=""
  bin="$(command -v opencode 2>/dev/null || true)"
  if [ -n "$bin" ]; then
    version="$(OPENCODE_DISABLE_AUTOUPDATE=1 "$bin" --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
    major="${version%%.*}"
    if [ -n "$major" ] && [ "$major" -ge 2 ] 2>/dev/null; then
      reason="OpenCode ${version} (2.x) detected; switch to the OpenCode 2 (opencode2) adapter."
      echo "atrium: ${reason}" >&2
    fi
  fi

  if [ -n "$reason" ] && command -v jq &>/dev/null; then
    jq -nc --argjson installed "$installed" --arg reason "$reason" \
      '{subcommand: "status", installed: $installed, activityHooks: $installed, reason: $reason}'
  else
    echo "{\"subcommand\": \"status\", \"installed\": ${installed}, \"activityHooks\": ${installed}}"
  fi
}

# Per-pane proof that the plugin loaded. The plugin writes
# <data dir>/adapter-state/opencode/loaded/<pane>.json when OpenCode loads it
# (api v1 on 1.x, v2 on 2.x, with the OpenCode version when it knows it). OpenCode
# 2.x silently skips a plugin it cannot load, leaving the pane with no guard,
# activity or context, so "no marker, or one whose process is gone" is
# `unconfirmed`: atrium shows such a pane as unguarded until it is confirmed.
# `degraded` means the plugin loaded but the command guard failed open at least
# once (old atrium CLI, timeout, unreadable answer); the marker carries why.
do_pane_guard() {
  local pane="${PANE_ARG:?pane-guard needs a pane id}"
  case "$pane" in */* | *..*) echo '{"error": "invalid pane id"}' >&2; exit 2 ;; esac
  local marker="${ATRIUM_DATA_DIR:-${HOME}/.atrium}/adapter-state/opencode/loaded/${pane}.json"
  # One path lookup and one jq pass; the plugin prunes old markers when it loads.
  # `confirmed` needs the writing process alive (kill -0; a recycled pid is a known
  # limit, see CHANGELOG.md).
  local out="" pid="" result=""
  if [ -f "$marker" ] && command -v jq &>/dev/null; then
    out="$(jq -r --arg pane "$pane" '
      "\(.pid // "")\t" + ({subcommand: "pane-guard", paneId: $pane,
        guard: (if .guard == "degraded" then "degraded" else "confirmed" end),
        api: (.api // null), opencodeVersion: (.opencodeVersion // null)}
        + (if .guard == "degraded"
           then {reason: .guardReason, firstFailedAt: .guardFirstFailedAt} else {} end)
        | tojson)' "$marker" 2>/dev/null || true)"
    pid="${out%%$'\t'*}"
    result="${out#*$'\t'}"
  fi
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    printf '%s\n' "$result"
  else
    printf '{"subcommand": "pane-guard", "paneId": "%s", "guard": "unconfirmed", "api": null, "opencodeVersion": null}\n' "$pane"
  fi
}

case "$SUBCOMMAND" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  status)    do_status ;;
  pane-guard) do_pane_guard ;;
  *)
    echo "{\"error\": \"Unknown subcommand: ${SUBCOMMAND}\"}" >&2
    exit 2
    ;;
esac
