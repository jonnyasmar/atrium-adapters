#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Install atrium hooks into Devin CLI's user config.
#
# Devin reads hooks from ~/.config/devin/config.json under the "hooks" key
# (Claude Code–compatible shape: {Event: [{matcher, hooks: [{type,command}]}]}).
# Docs: https://docs.devin.ai/cli/extensibility/hooks/overview
#
# Every atrium instance installs into this one global file, so commands name no
# instance: the pane resolves $ATRIUM_DATA_DIR at fire time.

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status>}"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/devin"
CONFIG_FILE="${CONFIG_DIR}/config.json"
ATRIUM_HOOK_MARKER_RE='atrium-runtime-hook|adapters/devin/devin-hook\.sh'

if ! command -v jq &>/dev/null; then
  echo '{"error": "jq is required for hook management"}' >&2
  exit 1
fi

# native Devin event : normalizer event : atrium event
EVENT_MAP=$'SessionStart\tsession-start\tsession-start
SessionEnd\tsession-end\tsession-end
PreToolUse\tpre-tool-use\tpre-tool-use
PostToolUse\tpost-tool-use\tpost-tool-use
UserPromptSubmit\tuser-prompt-submit\tuser-prompt-submit
Stop\tstop\tstop
PermissionRequest\tpermission-request\tpermission-request
PostCompaction\tpost-compact\tpost-compact'

# Devin runs hook commands through a shell, so env expansion works. Guard on
# missing adapter so a dead atrium instance never blocks the agent.
hook_command() {
  local norm="$1" emit="$2"
  printf 'ATRIUM_HOOK_MARKER=atrium-runtime-hook; f="${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/devin/devin-hook.sh"; [ -f "$f" ] || exit 0; exec bash "$f" %s %s' "$norm" "$emit"
}

build_all_hooks() {
  local hooks='{}' native norm emit cmd entry timeout
  while IFS=$'\t' read -r native norm emit; do
    [ -n "${native:-}" ] || continue
    cmd="$(hook_command "$norm" "$emit")"
    # Tool events use matcher ""; lifecycle events use "" as well (Devin docs).
    # The guard needs room to refuse after its 4 seconds (guard-hook.sh).
    timeout=10
    [ "$native" != PreToolUse ] || timeout=15
    entry="$(jq -n --arg cmd "$cmd" --argjson timeout "$timeout" \
      '[{matcher: "", hooks: [{type: "command", command: $cmd, timeout: $timeout}]}]')"
    hooks="$(jq --arg key "$native" --argjson entry "$entry" \
      '.[$key] = $entry' <<< "$hooks")"
  done <<< "$EVENT_MAP"
  printf '%s\n' "$hooks"
}

ensure_config() {
  mkdir -p "$CONFIG_DIR"
  if [[ ! -f "$CONFIG_FILE" ]]; then
    printf '{"version":1}\n' > "$CONFIG_FILE"
  fi
}

is_atrium_command() {
  local cmd="$1"
  [[ "$cmd" =~ $ATRIUM_HOOK_MARKER_RE ]]
}

do_install() {
  ensure_config
  local new_hooks original merged
  new_hooks="$(build_all_hooks)"
  original="$(cat "$CONFIG_FILE")"
  merged="$(jq --argjson new_hooks "$new_hooks" --arg marker "$ATRIUM_HOOK_MARKER_RE" '
    .hooks = (.hooks // {}) |
    reduce ($new_hooks | keys_unsorted[]) as $k (.;
      .hooks[$k] = (
        [(.hooks[$k] // [])[] | select(.hooks | all(.command | test($marker) | not))]
        + $new_hooks[$k]
      )
    )
  ' <<< "$original")"
  printf '%s\n' "$merged" > "$CONFIG_FILE"
  printf '{"subcommand":"install","installed":true}\n'
}

do_uninstall() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    printf '{"subcommand":"uninstall","uninstalled":true}\n'
    return
  fi
  local cleaned
  cleaned="$(jq --arg marker "$ATRIUM_HOOK_MARKER_RE" '
    if .hooks then
      .hooks |= with_entries(
        .value |= [.[] | select(.hooks | all(.command | test($marker) | not))]
        | select(.value | length > 0)
      )
      | if (.hooks | length) == 0 then del(.hooks) else . end
    else .
    end
  ' "$CONFIG_FILE")"
  printf '%s\n' "$cleaned" > "$CONFIG_FILE"
  printf '{"subcommand":"uninstall","uninstalled":true}\n'
}

do_status() {
  local installed=false
  if [[ -f "$CONFIG_FILE" ]]; then
    if jq -e --arg marker "$ATRIUM_HOOK_MARKER_RE" '
      [.hooks // {} | to_entries[] | .value[]?.hooks[]?.command]
      | any(test($marker))
    ' "$CONFIG_FILE" >/dev/null 2>&1; then
      installed=true
    fi
  fi
  printf '{"subcommand":"status","installed":%s}\n' "$installed"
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
