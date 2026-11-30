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
    # Devin ACP / hooks send optionIds: allow_once, allow_session, allow_always,
    # allow_always_global, switch_bypass, reject_once (kinds already ACP-shaped).
    # Map onto atrium's permission card + task-approve surface: options
    # allow|allowSession|deny, optionLabels, and a flat input.command when the
    # editableCommand / tool_input carries one.
    printf '%s' "$INPUT" | jq -c '
      def meta_get($obj; $key):
        (($obj._meta // {})[$key] // ($obj.meta // {})[$key] // null);

      (.tool_input // .input // {}) as $raw_input
      | (if ($raw_input | type) == "string" then
           (try ($raw_input | fromjson) catch {})
         elif ($raw_input | type) == "object" then $raw_input
         else {} end) as $ti
      | (.toolCall // $ti.toolCall // {}) as $tc
      | (
          $ti.command
          // meta_get($tc; "cognition.ai/editableCommand")
          // $tc.rawInput.command
          // $ti.editableCommand
          // null
        ) as $command
      | (
          $tc.title
          // meta_get($tc; "cognition.ai/permissionRule")
          // .tool_name
          // $ti.tool_name
          // (if ($command | type == "string" and length > 0)
             then ("Exec: " + $command) else "Permission request" end)
        ) as $name
      | (
          $tc.kind
          // (if ($command | type == "string" and length > 0) then "execute" else (.kind // "other") end)
        ) as $kind
      | ((.options // $ti.options // []) | if type == "array" then . else [] end) as $opts
      | (
          $opts
          | map(
              if type == "object" then .
              elif type == "string" then {optionId: ., kind: ., name: .}
              else empty end
            )
        ) as $option_objs
      | (
          reduce $option_objs[] as $o (
            {behaviors: [], labels: {}};
            ($o.optionId // $o.kind // "") as $id
            | ($o.kind // "") as $k
            | ($o.name // $id) as $label
            | if $id == "allow_once" or $k == "allow_once" or $id == "allow" then
                .behaviors += ["allow"]
                | .labels.allow = $label
              elif $id == "allow_session" or $id == "allowSession"
                   or $id == "allow_always" or $id == "allow_always_global"
                   or $id == "switch_bypass" or $k == "allow_always" then
                .behaviors += ["allowSession"]
                | .labels.allowSession = (
                    if (.labels.allowSession // null) == null then $label
                    elif $id == "allow_session" then $label
                    else .labels.allowSession end
                  )
              elif $id == "reject_once" or $id == "reject_always"
                   or $k == "reject_once" or $k == "reject_always"
                   or $id == "deny" or $id == "reject" then
                .behaviors += ["deny"]
                | .labels.deny = $label
              else .
              end
          )
          | .behaviors |= unique
        ) as $mapped
      | . + {
          name: $name,
          kind: $kind,
          tool_name: ($tc.kind // .tool_name // $kind),
          tool_input: (if ($command | type == "string") then
                         ({command: $command} | tojson)
                       elif ($ti | type == "object") then ($ti | tojson)
                       else (if ($raw_input | type) == "string" then $raw_input else ($raw_input | tojson) end)
                       end),
          tool_input_json: (
            if ($command | type == "string") then
              ($ti + {command: $command})
            else $ti end
          ),
          input: (
            (if ($command | type == "string") then {command: $command} else {} end)
            + (if ($ti | type == "object") then $ti else {} end)
            + (if ($tc | type == "object" and ($tc | length) > 0)
               then {toolCall: $tc} else {} end)
          ),
          options: (if ($mapped.behaviors | length) > 0
                    then $mapped.behaviors
                    else ["allow", "deny"] end),
          optionLabels: $mapped.labels,
          requestId: (.requestId // .request_id // null),
          toolUseId: (.toolUseId // $tc.toolCallId // null)
        }
      | if .requestId == null then del(.requestId) else . end
      | if .toolUseId == null then del(.toolUseId) else . end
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
