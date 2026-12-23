#!/usr/bin/env bash
# inject-context.sh — claude-code context injection via the hook server's
# context_injection pipeline (Epic 77).
#
# Usage: inject-context.sh <event>
#   event = session-start | user-prompt-submit | pre-tool-use | post-tool-use
#
# Atrium's context providers (Story 77.5: RunCommandStatusProvider) run in the
# hook server's context_injection pipeline (Story 77.4) and the assembled
# envelope rides the `atriumContext` field on the hook server's
# /api/adapter/<adapter>/<event> JSON response (Story 77.5). This script is the
# claude-code delivery: it POSTs the native hook payload to the hook server's
# HTTP route, reads `atriumContext`, and re-emits it in Claude Code's native
# envelope for that event:
#   - session-start    → raw text on stdout (identity envelope: Claude treats
#     SessionStart hook stdout as additionalContext directly).
#   - user-prompt-submit → {"hookSpecificOutput": {"hookEventName":
#     "UserPromptSubmit", "additionalContext": <envelope>}} (Epic 78 Story 78.3:
#     the context-injection pipeline atriumContext, additive to the existing
#     sigil/nudge UserPromptSubmit entries).
#   - pre-tool-use     → {"hookSpecificOutput": {"hookEventName": "PreToolUse",
#     "additionalContext": <envelope>}}.
#   - post-tool-use    → {"hookSpecificOutput": {"hookEventName": "PostToolUse",
#     "additionalContext": <envelope>}} (Epic 78 Story 78.3: the PostToolUse
#     payload carries the tool RESULT, so a post-action provider can read it).
#
# When there's nothing to inject (or anything fails) it emits the per-event
# no-op (empty body for session-start, `{}` for the JSON-envelope events) and
# exits 0 — the hook NEVER blocks the session or the tool call (fail-open,
# NFR5 / Rule 7). Budget: ONE HTTP round-trip to localhost.
set -uo pipefail

# Chat sidecar owns injection via SDK hooks — skip shell dual-fire.
# Still emit the per-event no-op so strict JSON hook parsers stay happy.
#
# session-start is exempt: the SDK's SessionStart callback never fires for
# chat panes, so this is their only session-start injection path (and the
# only thing that records the injection-log entry the chat UI's session
# marker anchors to). Every other event keeps the skip.
if [ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ] && [ "${1:-}" != "session-start" ]; then
  case "${1:-}" in
    user-prompt-submit | pre-tool-use | post-tool-use) printf '%s\n' '{}' ;;
  esac
  exit 0
fi

EVENT="${1:-}"

# Per-event no-op: SessionStart consumes raw stdout, so its no-op is an EMPTY
# body; the JSON-envelope events expect a JSON envelope, so their no-op is `{}`.
noop() {
  case "$EVENT" in
    user-prompt-submit | pre-tool-use | post-tool-use) printf '%s\n' '{}' ;;
    *) : ;; # session-start (and anything else): empty body
  esac
  exit 0
}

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

if [ "$EVENT" = "session-start" ]; then
  payload="$(exec jq -c '. + {atriumNotebookHook: true}' 2>/dev/null <<<"$payload")" \
    || payload='{"atriumNotebookHook":true}'
fi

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
    "http://127.0.0.1:${port}/api/adapter/claude-code/${EVENT}" 2>/dev/null
}
response="$(post "$payload")"
# 22 is an HTTP error. The server refuses a payload that isn't JSON, and gets an
# empty one instead; checking first would cost a process on every event.
if [ $? -eq 22 ] && ! jq -e . >/dev/null 2>&1 <<<"$payload"; then
  response="$(post '{}')"
fi

[ -n "$response" ] || noop

# One jq renders the envelope, after a line with the message receipt (or an empty one).
# SessionStart is the raw-text exception: Claude treats its stdout as context.
render='
  def chomp: if endswith("\n") then .[:-1] | chomp else . end;
  (.atriumContext // empty | tostring | chomp) as $context
  | select($context != "")
  | (.atriumMessageReceipt // ""),
    if $event == "session-start" then $context else {hookSpecificOutput: {
      hookEventName: {
        "session-start": "SessionStart",
        "user-prompt-submit": "UserPromptSubmit",
        "pre-tool-use": "PreToolUse",
        "post-tool-use": "PostToolUse"
      }[$event],
      additionalContext: $context
    }} end'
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
