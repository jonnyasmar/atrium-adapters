#!/usr/bin/env bash
# normalize-hook-payload.sh — OpenCode 2 adapter.
#
# Reads a post-tool-use payload from stdin, enriches write-tool calls with the
# `_atrium` envelope (see ../../HOOK_ENVELOPE.md), and writes the augmented
# payload to stdout.
#
# OpenCode 2.x write-tool surface (with 1.x fallback):
#   - `edit`                — hunk-level edit (`path` in 2.x, `filePath` in 1.x)
#   - `write`               — full-file write (`path` in 2.x, `filePath` in 1.x)
#   - `patch` / `apply_patch` — multi-file patch (renamed `apply_patch` → `patch` in 2.x)
#
# Non-write events pass through unchanged.

set -euo pipefail

input="$(cat)"

enriched="$(
  printf '%s' "$input" | jq -c '
    . as $p
    | (.tool // .tool_name // "") as $tool
    | (
        if (.args | type) == "object" then .args
        elif (.tool_input | type) == "object" then .tool_input
        elif (.tool_input | type) == "string" then (try (.tool_input | fromjson | if type == "object" then . else {} end) catch {})
        else {}
        end
      ) as $a
    | ([$a.path // $a.filePath] | map(select(type == "string" and length > 0))) as $paths
    | (
        if $tool == "edit" then
          {
            writeKind: "edit",
            filePaths: $paths,
            lineStart: null,
            lineEnd: null
          }
        elif $tool == "write" then
          {
            writeKind: "write",
            filePaths: $paths,
            lineStart: null,
            lineEnd: null
          }
        elif $tool == "patch" or $tool == "apply_patch" then
          {
            writeKind: "patch",
            filePaths: $paths,
            lineStart: null,
            lineEnd: null
          }
        else
          null
        end
      ) as $atrium
    | if $atrium != null then
        $p + {_atrium: $atrium}
      else
        $p
      end
  ' 2>/dev/null || true
)"

if [ -n "$enriched" ]; then
  printf '%s' "$enriched"
else
  printf '%s' "$input"
fi
