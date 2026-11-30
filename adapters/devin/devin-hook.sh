#!/usr/bin/env bash
# devin-hook.sh — relay a Devin lifecycle event to atrium as pane activity.
# Wired into ~/.config/devin/config.json by hooks.sh as:
#
#     devin-hook.sh <normalizer-event> <atrium-event>   (native payload on stdin)
#
# Devin loads user hooks for every `devin` process, so the relay stays inert
# outside an atrium pane and inside a chat pane whose activity already comes
# from atrium's ACP turn bridge. Always exits 0.

set -uo pipefail

NORM_EVENT="${1:-}"
ATRIUM_EVENT="${2:-$NORM_EVENT}"
[ -n "$NORM_EVENT" ] || exit 0

PAYLOAD="$(cat 2>/dev/null || true)"

# Outside an atrium pane: no-op. For PermissionRequest / PreToolUse Devin
# treats empty stdout as allow (only decision:block or exit 2 denies).
if [[ -z "${ATRIUM_PANE_ID:-}" ]]; then
  exit 0
fi

# Chat panes get activity from ACP; only keep the catastrophic-command guard.
if [[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" && "$NORM_EVENT" != "pre-tool-use" ]]; then
  exit 0
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="$(cd "$DIR/../.." 2>/dev/null && pwd || printf '%s' "$HOME/.atrium")"
case "$(basename "$DATA_DIR")" in
  .atrium-dev*) DEFAULT_CLI="$DATA_DIR/bin/atrium-dev" ;;
  *)            DEFAULT_CLI="$DATA_DIR/bin/atrium" ;;
esac
ATRIUM_CLI="${ATRIUM_CLI_PATH:-$DEFAULT_CLI}"
[[ -x "$ATRIUM_CLI" ]] || ATRIUM_CLI="atrium"

GUARD=""
if [[ "$NORM_EVENT" == "pre-tool-use" ]]; then
  case "$PAYLOAD" in
    *\"exec\"* | *\"tool_name\":\"exec\"*)
      GUARD="$(printf '%s' "$PAYLOAD" | "$ATRIUM_CLI" guard check --adapter devin 2>/dev/null)" || true
      case "$GUARD" in "{"*) ;; *) GUARD="" ;; esac
      ;;
  esac
  if [[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ]]; then
    [[ -z "$GUARD" ]] || printf '%s\n' "$GUARD"
    exit 0
  fi
fi

debug() {
  [[ "${ATRIUM_HOOK_DEBUG:-0}" == "0" ]] && return 0
  printf '[%s] [pane=%s] %s %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${ATRIUM_PANE_ID:-?}" "$NORM_EVENT" "$1" \
    >>"${TMPDIR:-/tmp}/atrium-devin-hooks.log" 2>/dev/null || true
}

debug "stdin=$(printf '%s' "$PAYLOAD" | head -c 2000)"

printf '%s' "$PAYLOAD" \
  | "${DIR}/normalize-hook-payload.sh" "$NORM_EVENT" 2>/dev/null \
  | "$ATRIUM_CLI" hook emit "$ATRIUM_EVENT" \
      --adapter devin --pane-id "$ATRIUM_PANE_ID" --json >/dev/null 2>&1 || true

debug "emit rc=$?"

# SessionStart / UserPromptSubmit can inject atrium context via hookSpecificOutput.
case "$NORM_EVENT" in
  session-start|user-prompt-submit)
    if [[ -x "${DIR}/inject-context.sh" ]]; then
      printf '%s' "$PAYLOAD" | "${DIR}/inject-context.sh" "$NORM_EVENT" || true
    fi
    ;;
esac

[[ -z "$GUARD" ]] || printf '%s\n' "$GUARD"
exit 0
