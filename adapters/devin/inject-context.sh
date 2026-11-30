#!/usr/bin/env bash
# inject-context.sh — print Devin hookSpecificOutput with atrium context, or {}.
# Used from SessionStart / UserPromptSubmit after the atrium emit relay.

set -uo pipefail

EVENT="${1:-user-prompt-submit}"
PAYLOAD="$(cat 2>/dev/null || true)"

if [[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ]] \
  || [[ -z "${ATRIUM:-}" ]] \
  || [[ -z "${ATRIUM_PANE_ID:-}" ]] \
  || ! command -v jq >/dev/null 2>&1; then
  printf '{}\n'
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

hook_event_name="UserPromptSubmit"
case "$EVENT" in
  session-start) hook_event_name="SessionStart" ;;
  user-prompt-submit) hook_event_name="UserPromptSubmit" ;;
esac

parts=""
append() {
  [[ -n "$1" ]] || return 0
  if [[ -n "$parts" ]]; then
    parts="${parts}"$'\n\n'"$1"
  else
    parts="$1"
  fi
}

if [[ "$EVENT" == "session-start" ]]; then
  for section in context agent director-rules skills projects; do
    chunk="$("$ATRIUM_CLI" skills resolve-manifest \
      --pane-id "${ATRIUM_PANE_ID}" --adapter devin --section "$section" 2>/dev/null)" || true
    append "$chunk"
  done
  notebook="$("$ATRIUM_CLI" memory notebook --context 2>/dev/null)" || true
  append "$notebook"
elif [[ "$EVENT" == "user-prompt-submit" ]]; then
  sigils="$("$ATRIUM_CLI" skills resolve-prompt-sigils \
    --pane-id "${ATRIUM_PANE_ID}" --adapter devin 2>/dev/null)" || true
  # resolve-prompt-sigils may already print a full Claude envelope; if so, pass through.
  if printf '%s' "$sigils" | jq -e '.hookSpecificOutput' >/dev/null 2>&1; then
    printf '%s\n' "$sigils"
    exit 0
  fi
  append "$sigils"
fi

if [[ -z "$parts" ]]; then
  printf '{}\n'
  exit 0
fi

jq -nc --arg event "$hook_event_name" --arg ctx "$parts" \
  '{hookSpecificOutput: {hookEventName: $event, additionalContext: $ctx}}'
