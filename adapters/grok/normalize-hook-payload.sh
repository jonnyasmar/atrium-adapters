#!/usr/bin/env bash
# normalize-hook-payload.sh — Grok adapter.
#
# Grok hook payloads use camelCase keys (`sessionId`, `toolName`,
# `toolInput`, `toolResult`, `prompt`, `workspaceRoot`, …) — confirmed
# against real hook stdin captured in atrium's /_state endpoint:
#   pre_tool_use     : sessionId, toolName, toolInput, toolUseId, …
#   post_tool_use    : sessionId, toolName, toolInput, toolResult, …
#   user_prompt_submit: sessionId, prompt, promptId, …
#   session_start    : sessionId, source, cwd, …
#   stop             : sessionId, cwd/workspaceRoot, …
#
# Atrium's activity-card reducer reads snake_case (`session_id`,
# `tool_name`, `tool_input`, `tool_response`, `user_prompt`) and
# filters out tool entries whose `tool_name` is missing — so without
# this remap the card shows "session present, no tool calls, no
# response".
#
# Argument: $1 = atrium event name. Stdin: native grok payload.
# Stdout: atrium-shaped payload (snake_case, with PostToolUse write-
# attribution envelope and Stop transcript-scrape for
# last_assistant_message).
#
# Fail-safe: if jq fails, the original payload is emitted verbatim so
# atrium's fallback extraction still fires.

set -uo pipefail

EVENT="${1:-}"
# Read stdin without starting a process. bash reads a pipe one byte at a time, so
# past the first 8 KB cat takes over: `read` succeeds only when it stopped early.
# Below, `$(exec jq … <<<…)` costs one process where `$(printf … | jq …)` costs
# three; this runs on every tool call.
input=""
if IFS= read -r -d '' -n 8192 input; then
  input="$input$(exec cat)"
fi

# Base remap applied to every event. Aliases camelCase grok keys onto
# atrium-side snake_case keys, strips grok's `<user_query>…</user_query>`
# wrapper from the prompt (grok always wraps; atrium's "last user
# prompt" line would otherwise render the literal tags). Preserves
# the originals (some downstream consumers still read camelCase) and
# tolerates missing fields per-event.
base="$(
  exec jq -c '
    . as $p
    # Strip the <user_query>...</user_query> wrapper grok always adds
    # around the user prompt. Non-greedy regex, no extended mode, with
    # the trailing ? suppressing the no-match error so events without a
    # .prompt field (every event except user_prompt_submit) pass clean.
    | (
        (.prompt // "") as $raw
        | ($raw | capture("^<user_query>[[:space:]]*(?<inner>(.|\\n)*?)[[:space:]]*</user_query>[[:space:]]*$")? // null) as $m
        | (if $m == null then $raw else $m.inner end)
      ) as $unwrapped_prompt
    | (
        (if has("sessionId")     then {session_id:        .sessionId}     else {} end) +
        (if has("workspaceRoot") then {workspace_root:    .workspaceRoot} else {} end) +
        (if has("toolName")      then {tool_name:         .toolName}      else {} end) +
        (if has("toolInput")     then {tool_input:        (.toolInput     | if type == "string" then . else tojson end)} else {} end) +
        (if has("toolResult")    then {tool_response:     (.toolResult    | if type == "string" then . else tojson end)} else {} end) +
        (if has("toolUseId")     then {tool_use_id:       .toolUseId}     else {} end) +
        (if has("prompt")        then {user_prompt:       $unwrapped_prompt, prompt: $unwrapped_prompt} else {} end) +
        (if has("promptId")      then {prompt_id:         .promptId}      else {} end) +
        (if has("transcriptPath") then {transcript_path:  .transcriptPath} else {} end)
      ) as $aliases
    | $p + $aliases
  ' 2>/dev/null <<<"$input"
)" || base="$input"

case "$EVENT" in
  post-tool-use|post-tool-use-failure)
    enriched="$(exec jq -c --arg event "$EVENT" '
      . as $p
      | (.tool_name // "") as $tool
      # tool_input may be a JSON string (from base remap of camelCase
      # input) or an object (when the fixture is already snake_case).
      # Parse-or-pass-through into an object for the file-path lookup.
      | (.tool_input // .toolInput // {}) as $ti_raw
      | (if ($ti_raw | type) == "object" then $ti_raw else ($ti_raw | fromjson? // {}) end) as $ti
      | (
          if ($tool == "edit_file" or $tool == "search_replace" or $tool == "Edit") then
            {
              writeKind: "edit",
              filePaths: ([$ti.file_path // $ti.target_file // $ti.path // $ti.file] | map(select(type == "string" and length > 0))),
              lineStart: null,
              lineEnd: null
            }
          elif ($tool == "write_file" or $tool == "create_file" or $tool == "Write") then
            {
              writeKind: "write",
              filePaths: ([$ti.file_path // $ti.target_file // $ti.path // $ti.file] | map(select(type == "string" and length > 0))),
              lineStart: null,
              lineEnd: null
            }
          elif ($tool == "MultiEdit") then
            {
              writeKind: "multi-edit",
              filePaths: ([$ti.file_path] | map(select(type == "string" and length > 0))),
              lineStart: null,
              lineEnd: null
            }
          else
            null
          end
        ) as $atrium
      | (if $event == "post-tool-use-failure" then
          {
            error: (
              .error
              // .message
              // .reason
              // (if (.tool_response // .toolResult // null) != null
                  then (.tool_response // .toolResult | if type == "string" then . else tojson end)
                  else "tool failed"
                 end)
            )
          }
        else
          {}
        end) as $fail
      | $p + $fail
      | if ($atrium != null) and (($atrium.filePaths // []) | length > 0) then
          . + {_atrium: $atrium}
        else
          .
        end
    ' 2>/dev/null <<<"$base")" || enriched="$base"
    printf '%s' "$enriched"
    ;;

  stop)
    # Grok writes chat history at:
    #   ~/.grok/sessions/<url-encoded-cwd>/<session_id>/chat_history.jsonl
    # Each line is {"type":"assistant"|"user"|"system","content":"…"}.
    # We want the LAST assistant message's content as plain text.
    chat_path="" session_id="" cwd=""
    {
      IFS= read -r chat_path
      IFS= read -r session_id
      IFS= read -r cwd
    } <<<"$(exec jq -r '
      (.transcript_path // .transcriptPath // ""),
      (.session_id // ""),
      (.cwd // .workspace_root // .workspaceRoot // "")
    ' 2>/dev/null <<<"$base")"
    # jq on Windows ends its lines with CRLF.
    chat_path="${chat_path%$'\r'}" session_id="${session_id%$'\r'}" cwd="${cwd%$'\r'}"

    if [ -n "$chat_path" ] && [ ! -f "$chat_path" ]; then
      chat_path=""
    fi

    if [ -z "$chat_path" ] && [ -n "$session_id" ] && [ -n "$cwd" ]; then
      encoded="$(printf '%s' "$cwd" | perl -MURI::Escape -e 'print uri_escape(<STDIN>);' 2>/dev/null || true)"
      [ -z "$encoded" ] && encoded="${cwd//\//%2F}"
      candidate="${HOME}/.grok/sessions/${encoded}/${session_id}/chat_history.jsonl"
      [ -f "$candidate" ] && chat_path="$candidate"
    fi

    if [ -n "$chat_path" ] && [ -f "$chat_path" ]; then
      # Wait for this turn's reply to be flushed before scraping — same
      # "stop fires before the final message lands" race fixed for claude-code
      # (the hook can otherwise read the previous turn's reply, "one behind").
      # <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
      # and `..` through it resolves physically, so find shared/ from the logical path.
      settle_dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
      case "$settle_dir" in
        */.managed/*/generations/*) settle_dir="${settle_dir%/.managed/*}" ;;
        *) settle_dir="${settle_dir%/*}" ;;
      esac
      settle="$settle_dir/shared/await-transcript-settle.sh"
      if [ -x "$settle" ]; then
        "$settle" grok "$chat_path"
      else
        echo "atrium: transcript settle wait missing: $settle" >&2
      fi
      # The payload is the first line; the history's last lines follow, read
      # back from the end.
      enriched="$(
        exec jq -cnR '
          def chomp: if endswith("\n") then .[:-1] | chomp else . end;
          (input | fromjson) as $payload
          | [inputs] as $lines
          | (first(
              range($lines | length - 1; -1; -1)
              | $lines[.] | select(contains("assistant")) | fromjson?
              | select(type == "object" and .type == "assistant")
              | .content | strings | select(length > 0)
            ) // "" | chomp) as $reply
          | $payload | if $reply == "" then . else . + {last_assistant_message: $reply} end
        ' 2>/dev/null < <(printf '%s\n' "$base"; exec tail -n 800 "$chat_path" 2>/dev/null)
      )" && [ -n "$enriched" ] && base="$enriched"
    fi
    printf '%s' "$base"
    ;;

  *)
    printf '%s' "$base"
    ;;
esac
