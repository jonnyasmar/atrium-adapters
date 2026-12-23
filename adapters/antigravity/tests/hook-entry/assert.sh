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
  sleep "${ATRIUM_STUB_GUARD_SLEEP:-0}"
  case "$payload" in
    *'rm -rf /'*) printf '{"decision":"deny","reason":"atrium refused a command that could erase /"}\n' ;;
  esac
  exit 0
fi
if [ "${1:-}" = "hook" ] && [ "${2:-}" = "emit" ]; then
  printf '%s %s\n' "$3" "$(printf '%s' "$payload" | jq -r '.session_id // "-"')" >>"${ATRIUM_STUB_LOG:?}"
  printf '%s\n' "$payload" >>"$ATRIUM_STUB_LOG.payloads"
fi
exit 0
EOF
chmod +x "$STUB_CLI"

# An agent running this from an atrium chat has the chat marker set.
unset ATRIUM_CHAT_SDK_HOOKS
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

# agy runs a command whose hook overran its limit (15 s in hooks.sh), so a guard
# that hasn't answered by 4 s is a refusal, and one that has is not.
LS="{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"ls\"}}}"
slow_guard() {
  printf '%s' "$LS" | ATRIUM_STUB_LOG="$TMP/slow" ATRIUM_STUB_GUARD_SLEEP="$1" bash "$ENTRY" pre-tool-use
}
started=$SECONDS
slow="$(slow_guard 9)"
took=$((SECONDS - started))
if [ "$(jq -r .decision <<<"$slow")" = deny ] && [[ "$slow" == *"did not run"* ]] && [ "$took" -lt 8 ]; then
  echo "ok  - a guard that doesn't answer in time refuses the command"
  pass=$((pass + 1))
else
  echo "FAIL - a guard that doesn't answer in time refuses the command: ${took}s $slow"
  fail=$((fail + 1))
fi
if [ "$(slow_guard 1)" = '{"decision":"allow"}' ]; then
  echo "ok  - a guard that answers late but in time still allows"
  pass=$((pass + 1))
else
  echo "FAIL - a guard that answers late but in time still allows"
  fail=$((fail + 1))
fi

# A refusal leaves nothing behind: not the guard, and nothing that holds agy's
# stderr, which agy reads until it closes. The guard here never reads its input.
# Without room for bash's temporary file (a full disk) the payload goes by pipe.
HUNG="$TMP/hung"
printf '#!/usr/bin/env bash\n[ "$1" = guard ] && exec sleep 9.6658\n' >"$HUNG"
chmod +x "$HUNG"
BIG="{\"conversationId\":\"$PARENT\",\"text\":\"$(printf '%200000s' '')\",${LS#\{}"
hung_guard() {
  local started=$SECONDS out left
  out="$(
    trap '' XFSZ
    [ "$1" = roomy ] || ulimit -f 0
    printf '%s' "$BIG" | ATRIUM_CHAT_SDK_HOOKS=1 ATRIUM_CLI_PATH="$HUNG" bash "$ENTRY" pre-tool-use 2>&1
  )"
  left="$(pgrep -f 'sleep 9\.6658' || true)"
  if [[ "$out" == *'"decision":"deny"'* ]] && [ $((SECONDS - started)) -lt 8 ] && [ -z "$left" ]; then
    echo "ok  - a hung guard is refused, stopped and lets go of stderr ($1 disk)"
    pass=$((pass + 1))
  else
    echo "FAIL - a hung guard is refused, stopped and lets go of stderr ($1 disk): $((SECONDS - started))s left=[$left] ${out:0:200}"
    fail=$((fail + 1))
  fi
}
hung_guard roomy
hung_guard full

# Nor does the report of a refusal, which goes out after the answer.
SLOW_REPORT="$TMP/slow-report"
printf '#!/usr/bin/env bash\n[ "$1" = guard ] && { echo %s; exit; }\nexec sleep 5.6658\n' "'$DENY'" >"$SLOW_REPORT"
chmod +x "$SLOW_REPORT"
started=$SECONDS
out="$(printf '%s' "$LS" | ATRIUM_CLI_PATH="$SLOW_REPORT" bash "$ENTRY" pre-tool-use 2>&1)"
if [ "$out" = "$DENY" ] && [ $((SECONDS - started)) -lt 4 ]; then
  echo "ok  - a refusal doesn't wait for its report"
  pass=$((pass + 1))
else
  echo "FAIL - a refusal doesn't wait for its report: $((SECONDS - started))s $out"
  fail=$((fail + 1))
fi

# The guard depends on nothing but the CLI. Without the normalizer, or with a
# broken one, only the reporting is lost. A backslash path is how Windows can
# name the script; here it finds no normalizer, there it must (checked on Windows).
RM="{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"rm -rf /\"}}}"
REAL_ENTRY="$ENTRY"
mkdir -p "$TMP/missing" "$TMP/broken" "$TMP/windows"
cp "$ENTRY" "$TMP/missing/agy-hook-entry.sh"
cp "$ENTRY" "$TMP/broken/agy-hook-entry.sh"
echo 'agy_normalize() { ((' >"$TMP/broken/normalize-hook-payload.sh"
cp "$ENTRY" "$TMP/windows/C:\\adapters\\antigravity\\agy-hook-entry.sh"
for ENTRY in "$TMP/missing/agy-hook-entry.sh" "$TMP/broken/agy-hook-entry.sh" 'C:\adapters\antigravity\agy-hook-entry.sh'; do
  cd "$TMP/windows"
  for surface in "" 1; do
    export ATRIUM_CHAT_SDK_HOOKS="$surface"
    check "no normalizer: still refused (${ENTRY#"$TMP/"}, chat=$surface)" pre-tool-use "$RM" "" "$DENY" 2>/dev/null
    check "no normalizer: still allowed (${ENTRY#"$TMP/"}, chat=$surface)" pre-tool-use "$LS" "" '{"decision":"allow"}' 2>/dev/null
    check "no normalizer: a turn's end still answers (${ENTRY#"$TMP/"}, chat=$surface)" stop \
      "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true}" "" '{}' 2>/dev/null
  done
  cd "$ROOT"
done
ENTRY="$REAL_ENTRY"
unset ATRIUM_CHAT_SDK_HOOKS

check "a child's ordinary command is allowed, without emitting" pre-tool-use \
  "{\"conversationId\":\"$CHILD\",\"parentConversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"ls\"}}}" \
  "" '{"decision":"allow"}'

check "the pane's own pre-tool-use still emits" pre-tool-use \
  "{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"view_file\",\"args\":{}}}" \
  "pre-tool-use $PARENT"

check "a not-fully-idle parent Stop still does not end the turn" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":false}" \
  ""

# What reaches atrium, whole: payload <name> <event> <payload> <jq test on the
# last payload emitted>.
payload() {
  local name="$1" event="$2" body="$3" test="$4"
  : >"$TMP/log.payloads"
  printf '%s' "$body" | ATRIUM_STUB_LOG="$TMP/log" bash "$ENTRY" "$event" >/dev/null
  if tail -n 1 "$TMP/log.payloads" | jq -e "$test" >/dev/null; then
    echo "ok  - $name"
    pass=$((pass + 1))
  else
    echo "FAIL - $name: $(tail -n 1 "$TMP/log.payloads" | cut -c1-300)"
    fail=$((fail + 1))
  fi
}

payload "a write carries its tool, stringified input and file" pre-tool-use \
  "{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"replace_file_content\",\"args\":{\"TargetFile\":\"/w/é.md\",\"StartLine\":3,\"EndLine\":9}}}" \
  '.tool_name == "replace_file_content" and (.tool_input | fromjson | .EndLine) == 9
   and ._atrium == {writeKind: "edit", filePaths: ["/w/é.md"], lineStart: 3, lineEnd: 9} and .toolCall.name'

# bash reads the first 8 KB itself and cat the rest: nothing may go missing on
# either side of the seam, in any locale.
for size in 8100 8192 60000; do
  text="$(printf "%${size}s" '' | sed 's/ /é/g')"
  for locale in C en_US.UTF-8; do
    LC_ALL="$locale" payload "a $size-character payload arrives whole ($locale)" post-tool-use \
      "{\"conversationId\":\"$PARENT\",\"text\":\"$text\"}" "(.text | length) == $size and .session_id" 2>/dev/null
  done
done

mkdir -p "$HOME/.gemini/antigravity-cli"
printf '%s\n' '{"display":"older"}' '{"display":"do \"this\"\nplease\n"}' >"$HOME/.gemini/antigravity-cli/history.jsonl"
payload "a new turn carries the latest prompt" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":0}" \
  '.user_prompt == "do \"this\"\nplease" and .prompt == .user_prompt'
# The history belongs to agy's terminal: in a chat, or for a prompt given at
# launch, its last line is some other session's prompt.
payload "agy's own copy of the prompt wins over the history" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":0,\"lastUserInput\":\"mine\\nyes\"}" \
  '.prompt == "mine\nyes" and .user_prompt == .prompt'
check "the turn's second model call is not a new prompt" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":1}" "session-start $PARENT" '{}'

# More replies than a pipe holds: `… | head -n 1` used to kill the normalizer
# under pipefail, and the Stop went out empty.
TRANSCRIPT="$TMP/transcript.jsonl"
jq -cn 'range(4000) | {type: "PLANNER_RESPONSE", source: "MODEL", content: "old \(.) \("x" * 60)"}' >"$TRANSCRIPT"
printf '%s\n' '{"type":"PLANNER_RESPONSE","source":"MODEL","content":"All \"done\".\nMore."}' \
  '{"type":"PLANNER_RESPONSE","source":"MODEL","content":""}' '{"type":"TOOL"}' >>"$TRANSCRIPT"
payload "the turn's end carries the final reply" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true,\"transcriptPath\":\"$TRANSCRIPT\"}" \
  '.last_assistant_message == "All \"done\"." and .session_id'
printf '{"type":"TOOL"}\n' >"$TRANSCRIPT"
printf '%s\n' '{"type":"PLANNER_RESPONSE","source":"MODEL","content":"real"}' \
  '{"type":"PLANNER_RESPONSE","source":"MODEL","content":true}' '7' '[]' >"$TRANSCRIPT"
payload "odd transcript lines don't lose the reply" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true,\"transcriptPath\":\"$TRANSCRIPT\"}" \
  '.last_assistant_message == "real"'
printf '{"type":"TOOL"}\n' >"$TRANSCRIPT"
payload "no reply in the transcript adds no field" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true,\"transcriptPath\":\"$TRANSCRIPT\"}" \
  '.session_id and (has("last_assistant_message") | not)'

# In a chat, atrium's chat runtime reports the prompt, the tool calls and the
# turn's end itself. A hook's end would arrive first and win, without what only
# the runtime knows. One session-start a turn is how a nested agy's spend is
# found. The guard stays.
export ATRIUM_CHAT_SDK_HOOKS=1
check "chat: a tool call is not reported twice" pre-tool-use \
  "{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"view_file\",\"args\":{}}}" "" '{"decision":"allow"}'
check "chat: nor is its end" post-tool-use "{\"conversationId\":\"$PARENT\"}" "" '{}'
check "chat: a catastrophic command is still refused" pre-tool-use \
  "{\"conversationId\":\"$PARENT\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"rm -rf /\"}}}" "" "$DENY"
check "chat: a new turn names its session and nothing else" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":0}" "session-start $PARENT" '{}'
check "chat: the turn's later model calls say nothing" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":12}" "" '{}'
check "chat: not even the second one" session-start \
  "{\"conversationId\":\"$PARENT\",\"invocationNum\":1}" "" '{}'
check "chat: the turn's end is the runtime's to report" stop \
  "{\"conversationId\":\"$PARENT\",\"fullyIdle\":true}" "" '{}'
unset ATRIUM_CHAT_SDK_HOOKS

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
