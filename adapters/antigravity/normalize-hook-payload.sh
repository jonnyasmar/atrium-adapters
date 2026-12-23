#!/usr/bin/env bash
# normalize-hook-payload.sh — Antigravity (agy) adapter.
#
# Rewrites agy's native hook payload into atrium's canonical field shape.
# agy-hook-entry.sh sources it, so a hook event costs one jq and no second
# bash; run directly, it reads the payload on stdin and prints the result:
#
#   normalize-hook-payload.sh <atrium event name>
#
# Field remapping (every event):
#   agy.conversationId   →  session_id            (atrium key for session lookup)
#
# Per-event augmentations:
#   pre-tool-use:
#     agy.toolCall.name  →  tool_name             (atrium activity card)
#     agy.toolCall.args  →  tool_input            (stringified)
#     _atrium envelope (HOOK_ENVELOPE.md write-attribution)
#   post-tool-use:
#     agy.error          →  error                 (already matches)
#     (PostToolUse stdin has NO toolCall; atrium's activity card uses
#      the PreToolUse-set tool name and just transitions on post.)
#   user-prompt-submit:
#     agy.lastUserInput  →  user_prompt, prompt
#     (An agy without that field: the last `display` in history.jsonl. Only a
#      guess: agy's terminal writes it, a chat doesn't, and a prompt given at
#      launch isn't there yet when the hook runs.)
#   stop:
#     The model's final reply, from the transcript  →  last_assistant_message

# Every event in one pass, over the payload and, for a prompt agy left out, the
# history line after it. Prints a JSON array of facts the entry branches on,
#   [is a child conversation, invocationNum, fullyIdle]
# then the payload. A third line follows session-start (the turn's
# user-prompt-submit payload, because agy fires one hook for both) and stop
# (the transcript's path).
#
# A child conversation is a subagent (agy's built-in agent() calls, a
# workflow's workers). agy names its parent on every hook of one; the pane's
# own conversation has neither field, or names itself.
AGY_NORMALIZE='
  def id(f): (f // "") | tostring;
  def chomp: if endswith("\n") then .[:-1] | chomp else . end;
  def write_kind: {
    write_to_file: "write",
    replace_file_content: "edit",
    multi_replace_file_content: "multi-edit"
  }[.];
  def with_tool:
    . as $p
    | (.toolCall.name // "") as $tool
    | (.toolCall.args // {}) as $args
    | (if $tool == "" then . else . + {tool_name: $tool, tool_input: ($args | tojson)} end)
    | ($tool | if type == "string" then write_kind else null end) as $kind
    | if $kind == null then .
      else [$args.TargetFile | select(type == "string" and length > 0)] as $files
        | if $files == [] then .
          else . + {_atrium: {
            writeKind: $kind,
            filePaths: $files,
            lineStart: (if $kind == "edit" then $args.StartLine // null else null end),
            lineEnd: (if $kind == "edit" then $args.EndLine // null else null end)
          }}
          end
      end;
  def with_prompt:
    (.lastUserInput // ((try input catch null) | .display?) // "") as $display
    | ($display | if type == "string" then . else tojson end | chomp) as $prompt
    | if $prompt == "" then . else . + {user_prompt: $prompt, prompt: $prompt} end;

  input
  | id(.conversationId) as $id
  | [id(.parentConversationId), id(.rootConversationId)] as $kin
  | [($kin | any(. != "" and . != $id)), .invocationNum // 0, .fullyIdle // false],
    ((if (.conversationId // "") == "" then . else . + {session_id: .conversationId} end)
      | if $event == "pre-tool-use" then (. as $base | try with_tool catch $base)
        elif $event == "user-prompt-submit" then with_prompt
        elif $event == "session-start" then ., with_prompt
        elif $event == "stop" then ., (.transcriptPath // "")
        else . end)'

# The first line of the model's last non-empty reply, added to the stop payload on
# the first line. The transcript's last lines follow, read back from the end.
AGY_REPLY='
  (input | fromjson) as $payload
  | [inputs] as $lines
  | (first(
      range($lines | length - 1; -1; -1)
      | $lines[.] | select(contains("PLANNER_RESPONSE")) | fromjson?
      | select(type == "object" and .type == "PLANNER_RESPONSE" and .source == "MODEL")
      | .content | strings | select(length > 0)
    ) // "") as $reply
  | ($reply | split("\n")[0] // "") as $line
  | $payload | if $line == "" then . else . + {last_assistant_message: $line} end'

# Read stdin into $payload without starting a process. bash reads a pipe one
# byte at a time, so past the first 8 KB cat takes over. `read` succeeds only
# when it stopped before the end of the input.
agy_read_payload() {
  payload=""
  if IFS= read -r -d '' -n 8192 payload; then
    payload="$payload$(exec cat)"
  fi
}

# agy_normalize <event>: $payload in; out:
#   agy_child, agy_inv, agy_idle  the facts above
#   normalized, agy_extra         the payload and the third line
# Without jq, or for a payload that is not a JSON object, the payload goes out
# as it came. The commands in $( ) are exec'd: bash would fork twice for each.
agy_normalize() {
  local event="$1" history="" out
  agy_child=false agy_inv=0 agy_idle=false
  normalized="$payload" agy_extra=""
  if [ -z "$payload" ]; then
    agy_inv=""
    return 0
  fi
  case "$event" in
    session-start | user-prompt-submit)
      local file="$HOME/.gemini/antigravity-cli/history.jsonl"
      [[ "$payload" == *'"lastUserInput"'* ]] || [ ! -f "$file" ] \
        || history="$(exec tail -n 1 "$file" 2>/dev/null)"
      ;;
  esac
  out="$(exec jq -cnr --arg event "$event" "$AGY_NORMALIZE" 2>/dev/null \
    <<<"$payload"$'\n'"$history")" || return 0
  {
    IFS='[,]' read -r _ agy_child agy_inv agy_idle _
    IFS= read -r normalized
    IFS= read -r agy_extra
  } <<<"$out"
  agy_extra="${agy_extra%$'\r'}" # jq on Windows ends its lines with CRLF
}

# Add the final reply to $normalized. atrium clears recentToolCalls on stop, so
# the reply is what keeps the activity card informative. agy's stdin doesn't
# carry it; the transcript.jsonl it names does.
agy_add_reply() {
  local out
  [ -n "$agy_extra" ] && [ -f "$agy_extra" ] || return 0
  out="$(
    exec jq -cnR "$AGY_REPLY" 2>/dev/null \
      < <(printf '%s\n' "$normalized"; exec tail -n 800 "$agy_extra" 2>/dev/null)
  )" && [ -n "$out" ] && normalized="$out"
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  agy_read_payload
  agy_normalize "${1:-}"
  [ "${1:-}" != stop ] || agy_add_reply
  printf '%s' "$normalized"
fi
