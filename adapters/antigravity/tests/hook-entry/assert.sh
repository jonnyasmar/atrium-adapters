#!/usr/bin/env bash
# assert.sh — agy-hook-entry routes only the pane's own conversation to the
# pane (atrium-issues#260). A subagent is a child conversation in the same agy
# process and inherits ATRIUM_PANE_ID; its fullyIdle Stop must not end the
# parent pane's turn. The atrium CLI is stubbed: we record what was emitted.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENTRY="$ROOT/agy-hook-entry.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

STUB_CLI="$TMP/atrium"
cat >"$STUB_CLI" <<'EOF'
#!/usr/bin/env bash
payload="$(cat)"
# `atrium guard check` refuses a catastrophic command with agy's deny shape.
if [ "${1:-}" = "guard" ] && [ "${2:-}" = "check" ]; then
  case "$payload" in
    *'rm -rf /'*) printf '{"decision":"deny","reason":"atrium refused a command that could erase /"}\n' ;;
  esac
  exit 0
fi
if [ "${1:-}" = "hook" ] && [ "${2:-}" = "emit" ]; then
  printf '%s %s\n' "$3" "$(printf '%s' "$payload" | jq -r '.session_id // "-"')" >>"${ATRIUM_STUB_LOG:?}"
fi
exit 0
EOF
chmod +x "$STUB_CLI"

export ATRIUM_CLI_PATH="$STUB_CLI"
export ATRIUM_PANE_ID="test-pane"
export ATRIUM_DATA_DIR="$TMP/data"
export ATRIUM_HOOK_DEBUG=0
export HOME="$TMP/home"
mkdir -p "$ATRIUM_DATA_DIR" "$HOME"

PARENT="parent-conv-0001"
CHILD="child-conv-0002"

pass=0
fail=0
# check <name> <event> <payload> <expected emits, one per line, or ""> [expected stdout]
check() {
  local name="$1" event="$2" payload="$3" expected="$4" expected_out="${5:-}"
  : >"$TMP/log"
  local out
  out="$(printf '%s' "$payload" | ATRIUM_STUB_LOG="$TMP/log" bash "$ENTRY" "$event")"
  local got
  got="$(cat "$TMP/log")"
  if [ "$got" = "$expected" ] && [ -n "$out" ] \
    && { [ -z "$expected_out" ] || [ "$out" = "$expected_out" ]; }; then
    echo "ok  - $name"
    pass=$((pass + 1))
  else
    echo "FAIL - $name"
    echo "       expected: $(printf '%s' "$expected" | tr '\n' ';')"
    echo "       got:      $(printf '%s' "$got" | tr '\n' ';')  stdout: $out"
    fail=$((fail + 1))
  fi
}

check "the pane's own fullyIdle Stop ends the turn" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true,\"hookEventName\":\"Stop\"}" \
  "stop $PARENT"

check "a parent naming itself as root still ends the turn" stop \
  "{\"conversationId\":\"$PARENT\",\"rootConversationId\":\"$PARENT\",\"fullyIdle\":true}" \
  "stop $PARENT"

check "a child conversation's fullyIdle Stop does not end the parent's turn" stop \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"rootConversationId\":\"$PARENT\",\"fullyIdle\":true,\"hookEventName\":\"Stop\"}" \
  ""

check "a grandchild named only by its root does not end the turn" stop \
  "{\"conversationId\":\"$CHILD\",\"rootConversationId\":\"$PARENT\",\"fullyIdle\":true}" \
  ""

check "a child's first invocation is not a new turn on the pane" session-start \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"invocationNum\":0}" \
  ""

check "a child's tool call is not the pane's" post-tool-use \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\"}" \
  ""

check "a child's pre-tool-use still answers agy (allow) without emitting" pre-tool-use \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"view_file\",\"args\":{}}}" \
  ""

DENY='{"decision":"deny","reason":"atrium refused a command that could erase /"}'
check "a child's catastrophic command is still refused, without emitting" pre-tool-use \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"rm -rf /\"}}}" \
  "" "$DENY"

check "a child's ordinary command is allowed, without emitting" pre-tool-use \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"ls\"}}}" \
  "" '{"decision":"allow"}'

check "the pane's own pre-tool-use still emits" pre-tool-use \
  "{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"view_file\",\"args\":{}}}" \
  "pre-tool-use $PARENT"

check "a not-fully-idle parent Stop still does not end the turn" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":false}" \
  ""

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
