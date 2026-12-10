#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage OpenCode 2 hook (plugin) installation for atrium.
#
# OpenCode 2.x auto-discovers directory plugins placed under
# `~/.config/opencode/plugins/<name>/` (`core/plugin/source-directory.ts`).
#
# IMPORTANT: Do NOT register `file://~/.config/opencode/plugins/atrium` in the
# shared `~/.config/opencode/opencode.json(c)` `plugin` array. OpenCode 1.x
# (1.19.6) also resolves configured directory entries with a package.json and
# deduplicates only by exact URL (not by plugin id), which would cause 1.x
# panes to load BOTH `plugins/atrium.js` and `plugins/atrium/` and double-emit
# every hook and double-inject the atrium manifest. Leaving `opencode.json`
# untouched keeps 1.x loading only its own `atrium.js` entry while 2.5.1
# auto-discovers `plugins/atrium/` (and deduplicates by plugin id `atrium`).
#
# Subcommands: install, uninstall, status, pane-guard <pane-id>
# Output: JSON to stdout, diagnostics to stderr

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status|pane-guard <pane-id>>}"
PANE_ARG="${2:-}"
PLUGINS_ROOT="${HOME}/.config/opencode/plugins"
PLUGIN_DIR="${PLUGINS_ROOT}/atrium"
PLUGIN_FILE="${PLUGIN_DIR}/index.js"
PLUGIN_PKG="${PLUGIN_DIR}/package.json"

ATRIUM_PLUGIN_MARKER='ATRIUM_HOOK_MARKER=atrium-runtime-hook'

ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_SOURCE="${ADAPTER_DIR}/plugin/atrium.js"

is_atrium_plugin() {
  [ -f "$1" ] && grep -q "$ATRIUM_PLUGIN_MARKER" "$1"
}

do_install() {
  if [ ! -f "$PLUGIN_SOURCE" ]; then
    echo "{\"error\": \"plugin template not found at ${PLUGIN_SOURCE}\"}" >&2
    exit 1
  fi

  mkdir -p "$PLUGIN_DIR"

  if [ -f "$PLUGIN_FILE" ] && ! is_atrium_plugin "$PLUGIN_FILE"; then
    echo "{\"error\": \"~/.config/opencode/plugins/atrium/index.js exists and was not created by atrium; refusing to overwrite\"}" >&2
    exit 1
  fi

  cp "$PLUGIN_SOURCE" "$PLUGIN_FILE"
  printf '{\n  "name": "atrium-opencode-plugin",\n  "type": "module",\n  "main": "./index.js",\n  "exports": {\n    ".": "./index.js"\n  }\n}\n' > "$PLUGIN_PKG"

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  if [ -f "$PLUGIN_FILE" ] && is_atrium_plugin "$PLUGIN_FILE"; then
    rm -f "$PLUGIN_FILE" "$PLUGIN_PKG"
    rmdir "$PLUGIN_DIR" 2>/dev/null || true
  fi
  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  local installed="false"
  if is_atrium_plugin "$PLUGIN_FILE" && [ -f "$PLUGIN_PKG" ]; then
    installed="true"
  fi
  echo "{\"subcommand\": \"status\", \"installed\": ${installed}, \"activityHooks\": ${installed}}"
}

# Per-pane proof that the plugin loaded. The plugin writes
# <data dir>/adapter-state/opencode2/loaded/<pane>.json when OpenCode 2 loads it.
do_pane_guard() {
  local pane="${PANE_ARG:?pane-guard needs a pane id}"
  case "$pane" in */* | *..*) echo '{"error": "invalid pane id"}' >&2; exit 2 ;; esac
  local marker="${ATRIUM_DATA_DIR:-${HOME}/.atrium}/adapter-state/opencode2/loaded/${pane}.json"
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
  install)    do_install ;;
  uninstall)  do_uninstall ;;
  status)     do_status ;;
  pane-guard) do_pane_guard ;;
  *)
    echo "{\"error\": \"Unknown subcommand: ${SUBCOMMAND}\"}" >&2
    exit 2
    ;;
esac
