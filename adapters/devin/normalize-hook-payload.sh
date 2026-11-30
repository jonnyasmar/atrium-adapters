#!/usr/bin/env bash
# normalize-hook-payload.sh — map Devin hook stdin onto atrium's field contract.
#
# Devin already sends session_id / tool_name / prompt / tool_input on most
# events (docs: lifecycle-hooks). We stringify tool_input, alias prompt →
# user_prompt, fold tool_response, and attach _atrium write attribution.

set -uo pipefail

EVENT="${1:-}"
INPUT="$(cat 2>/dev/null || true)"

emit_raw() { printf '%s' "$INPUT"; }

case "$EVENT" in
  user-prompt-submit)
    printf '%s' "$INPUT" | jq -c '
      (.prompt // .user_prompt // "") as $p
      | . + {prompt: $p, user_prompt: $p}
    ' 2>/dev/null || emit_raw
    ;;

  pre-tool-use|post-tool-use)
    printf '%s' "$INPUT" | jq -c --arg event "$EVENT" '
      . as $payload
      | (.tool_input // {}) as $ti
      | (
          if ($ti | type) == "string" then $ti
          else ($ti | tojson)
          end
        ) as $tool_input_text
      | $payload + {
          tool_input: $tool_input_text,
          tool_input_json: (if ($ti | type) == "object" then $ti else {} end)
        }
      | if $event == "post-tool-use" then
          (.tool_response // {}) as $tr
          | . + {
              tool_response: (
                if ($tr | type) == "string" then $tr
                elif ($tr | type) == "object" then
                  ($tr.output // $tr.result // ($tr | tojson))
                else ""
                end
              ),
              error: (
                if ($tr | type) == "object" and ($tr.success == false) then
                  ($tr.error // "tool failed")
                elif ($tr | type) == "object" and (($tr.error // null) != null) then
                  $tr.error
                else (.error // null)
                end
              )
            }
            | if .error == null then del(.error) else . end
        else .
        end
      | (.tool_name // "") as $tool
      | (
          $ti.path // $ti.file_path // $ti.filePath // $ti.target // ""
        ) as $path
      | if ($event == "pre-tool-use" or $event == "post-tool-use")
          and ($path | type == "string" and length > 0)
          and ($tool == "write" or $tool == "edit" or $tool == "apply_patch"
               or $tool == "notebook_edit") then
          . + {
            _atrium: {
              writeKind: (
                if $tool == "edit" or $tool == "notebook_edit" then "edit"
                elif $tool == "apply_patch" then "multi-edit"
                else "write"
                end
              ),
              filePaths: [$path],
              lineStart: null,
              lineEnd: null
            }
          }
        else .
        end
    ' 2>/dev/null || emit_raw
    ;;

  stop)
    # Prefer an explicit last_assistant_message; otherwise leave as-is (ACP
    # chat panes get the reply from the turn bridge).
    printf '%s' "$INPUT" | jq -c '
      (.last_assistant_message // .assistant_message // "") as $m
      | . + (if $m == "" then {} else {last_assistant_message: $m, assistant_message: $m} end)
    ' 2>/dev/null || emit_raw
    ;;

  permission-request)
    printf '%s' "$INPUT" | jq -c '
      (.tool_input // {}) as $ti
      | . + {
          tool_input: (if ($ti | type) == "string" then $ti else ($ti | tojson) end),
          tool_input_json: (if ($ti | type) == "object" then $ti else {} end)
        }
    ' 2>/dev/null || emit_raw
    ;;

  post-compact)
    printf '%s' "$INPUT" | jq -c '
      . + {summary: (.summary // "")}
    ' 2>/dev/null || emit_raw
    ;;

  *)
    emit_raw
    ;;
esac
