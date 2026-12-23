#!/usr/bin/env bash
# inject-context.sh — Grok event-hook context delivery.
# Usage: inject-context.sh <session-start|user-prompt-submit|pre-tool-use|post-tool-use>
set -uo pipefail

EVENT="${1:-}"

noop() {
  printf '%s\n' '{}'
  exit 0
}

# Chat sidecar owns injection; emit Grok's JSON no-op envelope.
[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || noop

case "$EVENT" in
  session-start | user-prompt-submit | pre-tool-use | post-tool-use) ;;
  *) noop ;;
esac

command -v jq >/dev/null 2>&1 || noop
command -v curl >/dev/null 2>&1 || noop
[ -n "${ATRIUM:-}" ] || noop

# Read stdin without starting a process. bash reads a pipe one byte at a time, so
# past the first 8 KB cat takes over: `read` succeeds only when it stopped early.
payload=""
if IFS= read -r -d '' -n 8192 payload; then
  payload="$payload$(exec cat)"
fi
# Only an object is worth sending; what is broken inside one shows up below.
case "$payload" in
  "{"*) ;;
  *)
    payload="${payload#"${payload%%[![:space:]]*}"}"
    [ "${payload:0:1}" = "{" ] || payload='{}'
    ;;
esac

data_dir="${ATRIUM_DATA_DIR:-$HOME/.atrium}"
port_file="${data_dir}/hook-port"
[ -f "$port_file" ] || noop
port=""
IFS= read -r port <"$port_file" || true
[ -n "$port" ] || noop

post() {
  exec curl -fsS \
    --max-time 2 \
    --connect-timeout 1 \
    -X POST \
    -H "Content-Type: application/json" \
    -H "X-Atrium-Pane-Id: ${ATRIUM_PANE_ID:-}" \
    --data-binary "$1" \
    "http://127.0.0.1:${port}/api/adapter/grok/${EVENT}" 2>/dev/null
}
response="$(post "$payload")"
# 22 is an HTTP error. The server refuses a payload that isn't JSON, and gets an
# empty one instead; checking first would cost a process on every event.
if [ $? -eq 22 ] && ! jq -e . >/dev/null 2>&1 <<<"$payload"; then
  response="$(post '{}')"
fi

[ -n "$response" ] || noop

# One jq renders the envelope.
render='
  def chomp: if endswith("\n") then .[:-1] | chomp else . end;
  (.atriumContext // empty | tostring | chomp) as $context
  | select($context != "")
  | {hookSpecificOutput: {
      hookEventName: {
        "session-start": "SessionStart",
        "user-prompt-submit": "UserPromptSubmit",
        "pre-tool-use": "PreToolUse",
        "post-tool-use": "PostToolUse"
      }[$event],
      additionalContext: $context
    }}'
output="$(exec jq -c --arg event "$EVENT" "$render" 2>/dev/null <<<"$response")" || true
# Absent / null context ⇒ nothing to inject ⇒ no-op.
[ -n "$output" ] || noop
printf '%s\n' "$output"
exit 0
