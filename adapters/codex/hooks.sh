#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage Codex hook installation for atrium.
# Codex hooks require TWO config changes:
#   1. Enable `hooks = true` under `[features]` in ~/.codex/config.toml
#      (feature flag; renamed from the deprecated `codex_hooks` key — install
#      migrates the deprecated line to the new key when present)
#   2. Write hook definitions into ~/.codex/hooks.json under .hooks.<Event>
# Subcommands: install, uninstall, status
# Output: JSON to stdout, diagnostics to stderr

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status>}"
CONFIG_TOML="${HOME}/.codex/config.toml"
HOOKS_JSON="${HOME}/.codex/hooks.json"
# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
# and `..` through it resolves physically, so find shared/ from the logical path.
ADAPTER_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$ADAPTER_DIR" in
  */.managed/*/generations/*) SHARED_DIR="${ADAPTER_DIR%/.managed/*}/shared" ;;
  *) SHARED_DIR="${ADAPTER_DIR%/*}/shared" ;;
esac
source "$SHARED_DIR/config-file.sh"
CONFIG_LOCK="${HOME}/.codex/.atrium-hooks.lock"
TRUST_LOCK_SHELL=0

if ! command -v jq &>/dev/null; then
  echo '{"error": "jq is required for hook management"}' >&2
  exit 1
fi

# Marker embedded as the first statement of every atrium-owned hook command.
# The regex matches both current and legacy command shapes so install and
# uninstall can still clean up entries written by prior releases.
ATRIUM_HOOK_MARKER_RE='atrium-runtime-hook|atrium hook emit|skills resolve-manifest|skills resolve-prompt-sigils|atrium/hook-port|/resolve|pane-name-check\.sh|inject-context\.sh'

# Install and launch verification share generation-owned data, never a user-file allowlist.
build_all_hooks() {
  jq '.hooks' "$ADAPTER_DIR/hook-definitions.json"
}

ensure_codex_dir() {
  local dir
  dir="$(dirname "$CONFIG_TOML")"
  [ -d "$dir" ] || mkdir -p "$dir"
}

ensure_hooks_file() {
  ensure_codex_dir
  [ -f "$HOOKS_JSON" ] || echo '{}' > "$HOOKS_JSON"
}

# Enable the hooks feature flag in config.toml. Duplicate [features] tables are
# invalid TOML, so consolidate their unique keys into the first table while
# replacing legacy/current hook flags with one canonical `hooks = true` entry.
enable_hooks_feature() {
  ensure_codex_dir

  if [ ! -f "$CONFIG_TOML" ]; then
    printf '[features]\nhooks = true\n' > "$CONFIG_TOML"
    return 0
  fi

  local tmp
  tmp="$(atrium_config_temp "$CONFIG_TOML")"
  awk '
    function feature_key(line, key) {
      if (line !~ /^[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*=/) return ""
      key = line
      sub(/^[[:space:]]*/, "", key)
      sub(/[[:space:]]*=.*/, "", key)
      return key
    }
    function emit_features(    i) {
      print "[features]"
      print "hooks = true"
      for (i = 1; i <= feature_count; i++) print feature_lines[i]
    }
    {
      if ($0 ~ /^[[:space:]]*\[[[:space:]]*features[[:space:]]*\][[:space:]]*$/) {
        if (!seen_features) {
          seen_features = 1
          output[++output_count] = feature_marker
        }
        in_features = 1
        next
      }
      if ($0 ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/) in_features = 0

      if (in_features) {
        key = feature_key($0)
        if (key == "hooks" || key == "codex_hooks") next
        if (key != "" && seen_feature_key[key]++) next
        feature_lines[++feature_count] = $0
        next
      }

      if ($0 ~ /^[[:space:]]*codex_hooks[[:space:]]*=/) next
      output[++output_count] = $0
    }
    END {
      if (!seen_features) {
        for (i = 1; i <= output_count; i++) print output[i]
        if (output_count > 0 && output[output_count] != "") print ""
        emit_features()
      } else {
        for (i = 1; i <= output_count; i++) {
          if (output[i] == feature_marker) emit_features()
          else print output[i]
        }
      }
    }
  ' feature_marker="__ATRIUM_FEATURES__" "$CONFIG_TOML" > "$tmp"
  commit_hook_config "$tmp" "$CONFIG_TOML"
}

disable_hooks_feature() {
  [ -f "$CONFIG_TOML" ] || return 0
  if grep -qE '^\s*(codex_hooks|hooks)\s*=' "$CONFIG_TOML" 2>/dev/null; then
    local tmp
    tmp="$(atrium_config_temp "$CONFIG_TOML")"
    # Flip both legacy `codex_hooks` and current `hooks` to false. Leaving
    # the legacy key behind would re-trigger the deprecation warning, but
    # disable is non-destructive by contract — users who want it gone can
    # delete the line manually.
    sed -E 's/^([[:space:]]*(codex_hooks|hooks)[[:space:]]*=[[:space:]]*).*/\1false/' "$CONFIG_TOML" > "$tmp"
    commit_hook_config "$tmp" "$CONFIG_TOML"
  fi
}

# Strip [mcp_servers.atrium] / [mcp_servers.atrium.env] blocks from config.toml.
# Legacy cleanup from when atrium shipped an MCP server instead of the CLI skill.
remove_atrium_mcp_config() {
  [ -f "$CONFIG_TOML" ] || return 0
  local tmp
  tmp="$(atrium_config_temp "$CONFIG_TOML")"
  awk '
    BEGIN { skip = 0 }
    /^\[mcp_servers\.atrium(\.env)?\]$/ { skip = 1; next }
    /^\[/ { if (skip) skip = 0 }
    !skip { print }
  ' "$CONFIG_TOML" > "$tmp"
  commit_hook_config "$tmp" "$CONFIG_TOML"
}

uninstall_mcp_server() {
  # Keep this edit on our symlink-preserving writer too.
  remove_atrium_mcp_config
}

# Resolve a runnable Python 3 into PYTHON. On Windows `python3` is often the
# Microsoft Store app-execution alias (...\Microsoft\WindowsApps\python3): it
# exists but runs nothing, while python.org and conda installs answer to
# `python` or the `py -3` launcher. Inline rather than in ../shared: sourcing
# that costs two subshells per call on Windows.
find_python() {
  local name path
  for name in python3 python py; do
    hash "$name" 2>/dev/null || continue
    path="$name"
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      path="${BASH_CMDS[$name]:-$name}"
      shopt -s nocasematch
      case "$path" in
        */microsoft/windowsapps/*)
          shopt -u nocasematch
          continue
          ;;
      esac
      shopt -u nocasematch
    fi
    PYTHON=("$path")
    [ "$name" != py ] || PYTHON+=(-3)
    return 0
  done
  return 1
}

# Trust only this generation's exact definitions under the canonical home and
# its existing aliases. Preserve user trust and carry disables by identity.
trust_all_hooks() {
  if ! find_python; then
    echo "atrium hooks: no runnable Python 3 (tried python3, python, py -3), skipping auto-trust" >&2
    return 0
  fi
  local tmp
  tmp="$(atrium_config_temp "$CONFIG_TOML")"
  if ! "${PYTHON[@]}" "$ADAPTER_DIR/hook-trust.py" "$HOOKS_JSON" "$CONFIG_TOML" "$ADAPTER_DIR/hook-definitions.json" --disabled-identities "${1:-[]}" > "$tmp"
  then
    rm -f "$tmp"
    return 1
  fi
  commit_hook_config "$tmp" "$CONFIG_TOML"
}

untrust_atrium_hooks() {
  [ -f "$CONFIG_TOML" ] || return 0
  if [ "$TRUST_LOCK_SHELL" = 1 ]; then
    echo "atrium hooks: no runnable Python 3 (tried python3, python, py -3), leaving atrium's hook trust entries in config.toml" >&2
    return 0
  fi
  local tmp
  tmp="$(atrium_config_temp "$CONFIG_TOML")"
  if ! "${PYTHON[@]}" "$ADAPTER_DIR/hook-trust.py" "$HOOKS_JSON" "$CONFIG_TOML" "$ADAPTER_DIR/hook-definitions.json" --uninstall > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  commit_hook_config "$tmp" "$CONFIG_TOML"
}

has_atrium_hooks_in() {
  local keys_json
  keys_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  jq -r \
    --argjson keys "$keys_json" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '[$keys[] as $k | (.hooks[$k] // [])[] | .hooks[]?.command] | any(test($marker))' \
    "$HOOKS_JSON" 2>/dev/null || echo "false"
}

lock_hook_config() {
  ensure_codex_dir
  local target
  target="$(atrium_config_target "$CONFIG_TOML")"
  CONFIG_LOCK="${target}.atrium-trust-lock"
  if ! find_python; then
    # Same owner protocol without an interpreter; trust itself is skipped
    # (and says so) because hook-trust.py needs Python.
    TRUST_LOCK_SHELL=1
    source "$ADAPTER_DIR/hook-trust-lock.sh"
    atrium_config_lock "${HOME}/.codex/.atrium-hooks.lock"
    if ! trust_lock_acquire "$CONFIG_LOCK"; then
      echo "atrium: hook trust lock unavailable; guard unverified: $CONFIG_LOCK" >&2
      exit 1
    fi
    ATRIUM_CODEX_TRUST_NONCE="$TRUST_LOCK_NONCE"
    trap 'trust_lock_release "$CONFIG_LOCK" "$ATRIUM_CODEX_TRUST_NONCE"; atrium_config_unlock' EXIT
    return 0
  fi
  if [ -n "${ATRIUM_CODEX_TRUST_NONCE:-}" ]; then
    "${PYTHON[@]}" "$ADAPTER_DIR/hook-trust-lock.py" validate "$CONFIG_LOCK" "$ATRIUM_CODEX_TRUST_NONCE"
    return
  fi
  atrium_config_lock "${HOME}/.codex/.atrium-hooks.lock"
  if ! "${PYTHON[@]}" "$ADAPTER_DIR/hook-trust-lock.py" run "$CONFIG_LOCK" "$BASH" "$0" "$SUBCOMMAND"; then
    echo "atrium: hook trust lock unavailable; guard unverified: $CONFIG_LOCK" >&2
    exit 1
  fi
  exit 0
}

commit_hook_config() {
  if [ "$TRUST_LOCK_SHELL" = 1 ]; then
    trust_lock_validate "$CONFIG_LOCK" "$ATRIUM_CODEX_TRUST_NONCE" || exit 1
  else
    "${PYTHON[@]}" "$ADAPTER_DIR/hook-trust-lock.py" validate "$CONFIG_LOCK" "$ATRIUM_CODEX_TRUST_NONCE"
  fi
  atrium_config_commit "$@"
}

do_install() {
  local new_hooks disabled_definitions
  new_hooks="$(build_all_hooks)"

  lock_hook_config
  enable_hooks_feature
  ensure_hooks_file
  disabled_definitions='[]'
  if [ "$TRUST_LOCK_SHELL" != 1 ]; then
    disabled_definitions="$("${PYTHON[@]}" "$ADAPTER_DIR/hook-trust.py" "$HOOKS_JSON" "$CONFIG_TOML" "$ADAPTER_DIR/hook-definitions.json" --disabled)"
  fi

  # Deep-merge atrium hooks under the .hooks wrapper. Also strip legacy
  # root-level SessionStart/SessionEnd/on_user_prompt keys that older
  # releases wrote before the wrapper was introduced.
  local updated
  updated="$(jq \
    --argjson new_hooks "$new_hooks" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    .hooks = (.hooks // {}) |
    reduce ($new_hooks | keys_unsorted[]) as $k (.;
      .hooks[$k] = (
        [(.hooks[$k] // [])[] | select(.hooks | all(.command | test($marker) | not))]
        + $new_hooks[$k]
      )
    )
    | del(.SessionStart, .SessionEnd, .on_user_prompt)
    ' "$HOOKS_JSON")"

  local tmp
  tmp="$(atrium_config_temp "$HOOKS_JSON")"
  printf '%s\n' "$updated" > "$tmp"
  commit_hook_config "$tmp" "$HOOKS_JSON"

  uninstall_mcp_server
  trust_all_hooks "$disabled_definitions"

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  lock_hook_config
  disable_hooks_feature
  untrust_atrium_hooks

  if [ ! -f "$HOOKS_JSON" ]; then
    uninstall_mcp_server
    echo '{"subcommand": "uninstall", "uninstalled": true}'
    return
  fi

  local updated
  updated="$(jq \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    if .hooks then
      .hooks |= with_entries(
        .value |= map(
          .hooks |= map(select(.command | test($marker) | not))
          | select(.hooks | length > 0)
        )
        | select(.value | length > 0)
      )
      | if (.hooks | length) == 0 then del(.hooks) else . end
    else . end
    | del(.SessionStart, .SessionEnd, .on_user_prompt)
    ' "$HOOKS_JSON")"

  local tmp
  tmp="$(atrium_config_temp "$HOOKS_JSON")"
  printf '%s\n' "$updated" > "$tmp"
  commit_hook_config "$tmp" "$HOOKS_JSON"

  uninstall_mcp_server

  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  # Session is installed iff the feature flag is enabled AND both
  # SessionStart and SessionEnd carry atrium hooks.
  local has_feature=false
  if [ -f "$CONFIG_TOML" ] && grep -qE '^\s*(codex_hooks|hooks)\s*=\s*true' "$CONFIG_TOML" 2>/dev/null; then
    has_feature=true
  fi

  local session="false" activity="false"
  if [ -f "$HOOKS_JSON" ]; then
    local start end
    start="$(has_atrium_hooks_in SessionStart)"
    end="$(has_atrium_hooks_in SessionEnd)"
    if [ "$start" = "true" ] && [ "$end" = "true" ]; then
      session="true"
    fi
    activity="$(has_atrium_hooks_in PreToolUse PostToolUse Stop UserPromptSubmit PermissionRequest SubagentStart SubagentStop)"
  fi

  local installed="false"
  if [ "$has_feature" = "true" ] && [ "$session" = "true" ]; then
    installed="true"
  fi

  echo "{\"subcommand\": \"status\", \"installed\": ${installed}, \"activityHooks\": ${activity}}"
}

case "$SUBCOMMAND" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  status)    do_status ;;
  *)
    echo "{\"error\": \"Unknown subcommand: ${SUBCOMMAND}\"}" >&2
    exit 2
    ;;
esac
