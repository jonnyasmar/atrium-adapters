#!/usr/bin/env bash
# inject-context.sh — codex context injection via the hook server's
# context_injection pipeline (Epic 77).
#
# Usage: inject-context.sh <event>
#   event = session-start | user-prompt-submit | pre-tool-use | post-tool-use
#
# Atrium's context providers (Story 77.5: RunCommandStatusProvider) run in the
# hook server's context_injection pipeline (Story 77.4) and the assembled
# envelope rides the `atriumContext` field on the hook server's
# /api/adapter/<adapter>/<event> JSON response (Story 77.5). This script is the
# codex delivery: it POSTs the native hook payload to the hook server's HTTP
# route, reads `atriumContext`, and re-emits it in codex's native envelope for
# that event. codex (unlike claude-code, whose SessionStart consumes raw
# stdout) consumes the hookSpecificOutput envelope at every injectable event
# (live-probed):
#   {"hookSpecificOutput": {"hookEventName": "SessionStart"|"UserPromptSubmit"
#                           |"PreToolUse"|"PostToolUse",
#                           "additionalContext": <envelope>}}
# Epic 78 Story 78.3 adds user-prompt-submit (the context-injection pipeline
# atriumContext, additive to the existing sigil/nudge UserPromptSubmit entries)
# and post-tool-use (whose payload carries the tool RESULT for post-action
# providers).
#
# When there's nothing to inject (or anything fails) it emits the per-event
# no-op (empty for raw SessionStart, `{}` for JSON-envelope events) and exits 0
# — the hook NEVER blocks the session or tool call (fail-open, NFR5 / Rule 7).
# Budget: ONE HTTP round-trip to localhost.
set -uo pipefail

EVENT="${1:-}"

# Per-event no-op. SessionStart consumes raw stdout, so its no-op is empty;
# Codex's strict parser requires `{}` for JSON-envelope events.
noop() {
  case "$EVENT" in
    user-prompt-submit | pre-tool-use | post-tool-use) printf '%s\n' '{}' ;;
    *) : ;;
  esac
  exit 0
}

# Chat sidecar owns injection. Keep the native hook parser satisfied without
# contacting the hook server or double-delivering daemon-owned context.
[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || noop

case "$EVENT" in
  session-start | user-prompt-submit | pre-tool-use | post-tool-use) ;;
  *) noop ;;
esac

command -v jq >/dev/null 2>&1 || noop
command -v curl >/dev/null 2>&1 || noop
[ -n "${ATRIUM:-}" ] || noop

# Empty/garbage stdin degrades to `{}` so we still POST.
#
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

# Discover the hook server port (written by the running app, per data-dir).
data_dir="${ATRIUM_DATA_DIR:-$HOME/.atrium}"
port_file="${data_dir}/hook-port"
[ -f "$port_file" ] || noop
port=""
IFS= read -r port <"$port_file" || true
[ -n "$port" ] || noop

# POST to the hook server's route for this event. The pane id rides the
# X-Atrium-Pane-Id header (the route reads it for pane→workspace resolution).
# Short timeouts keep the hook well under budget; any failure → no-op.
post() {
  exec curl -fsS \
    --max-time 2 \
    --connect-timeout 1 \
    -X POST \
    -H "Content-Type: application/json" \
    -H "X-Atrium-Message-Context: 1" \
    -H "X-Atrium-Pane-Id: ${ATRIUM_PANE_ID:-}" \
    --data-binary "$1" \
    "http://127.0.0.1:${port}/api/adapter/codex/${EVENT}" 2>/dev/null
}
response="$(post "$payload")"
# 22 is an HTTP error. The server refuses a payload that isn't JSON, and gets an
# empty one instead; checking first would cost a process on every event.
if [ $? -eq 22 ] && ! jq -e . >/dev/null 2>&1 <<<"$payload"; then
  response="$(post '{}')"
fi

[ -n "$response" ] || noop

# One jq renders the envelope, after a line with the message receipt (or an empty one).
render='
  def chomp: if endswith("\n") then .[:-1] | chomp else . end;
  (.atriumContext // empty | tostring | chomp) as $context
  | select($context != "")
  | (.atriumMessageReceipt // ""),
    {hookSpecificOutput: {
      hookEventName: {
        "session-start": "SessionStart",
        "user-prompt-submit": "UserPromptSubmit",
        "pre-tool-use": "PreToolUse",
        "post-tool-use": "PostToolUse"
      }[$event],
      additionalContext: $context
    }}'
output="$(exec jq -cr --arg event "$EVENT" "$render" 2>/dev/null <<<"$response")" || true
# Absent / null context ⇒ nothing to inject ⇒ no-op.
[ -n "$output" ] || noop
receipt="${output%%$'\n'*}"
printf '%s\n' "${output#*$'\n'}" || exit 0
# Only settle after the native envelope reached stdout. An interrupted hook
# retains an uncertain receipt and is never automatically replayed.
receipt="${receipt%$'\r'}" # jq on Windows ends its lines with CRLF
if [ -n "$receipt" ]; then
  curl -fsS --max-time 1 --connect-timeout 1 -X POST \
    -H "Content-Type: application/json" --data-binary "$receipt" \
    "http://127.0.0.1:${port}/api/terminal-message-receipt" >/dev/null 2>&1 || true
fi
exit 0
