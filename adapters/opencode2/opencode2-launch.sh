#!/usr/bin/env bash
# opencode2-launch.sh — exec `opencode2 --standalone` with launch-time config
# merged into OPENCODE_CONFIG_CONTENT.
#
# OpenCode 2.x removed root TUI `--model` and `--agent` flags (they exit 1)
# and exposes Code Mode / 2.x feature toggles through config (`experimental.*`).
# JSON cannot ride the terminal launch line directly because atrium joins
# terminal argv with spaces, so build_launch_command.sh / build_resume_command.sh
# pass structured `--atrium-*` flags to this wrapper before `--`.
#
# Preserves any existing JSON object in OPENCODE_CONFIG_CONTENT (e.g. atrium's
# custom providers). An unparseable or non-object existing value is left alone.

set -euo pipefail

MODEL=""
EFFORT=""
AGENT=""
CODEMODE=""
TODO=0
SESSION_SEARCH=0
COMPACTION_JOBS=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --atrium-model)
      [ "$#" -ge 2 ] || break
      MODEL="$2"
      shift 2
      ;;
    --atrium-effort)
      [ "$#" -ge 2 ] || break
      EFFORT="$2"
      shift 2
      ;;
    --atrium-agent)
      [ "$#" -ge 2 ] || break
      AGENT="$2"
      shift 2
      ;;
    --atrium-codemode)
      [ "$#" -ge 2 ] || break
      CODEMODE="$2"
      shift 2
      ;;
    --atrium-todo)
      TODO=1
      shift
      ;;
    --atrium-session-search)
      SESSION_SEARCH=1
      shift
      ;;
    --atrium-compaction-jobs)
      COMPACTION_JOBS=1
      shift
      ;;
    --)
      shift
      break
      ;;
    *)
      break
      ;;
  esac
done

MODEL_SPEC="$MODEL"
if [ -n "$MODEL" ] && [ -n "$EFFORT" ] && [[ "$MODEL" != *"#"* ]]; then
  MODEL_SPEC="${MODEL}#${EFFORT}"
fi

HAS_PATCH=0
if [ -n "$MODEL_SPEC" ] || [ -n "$AGENT" ] || [ -n "$CODEMODE" ] \
   || [ "$TODO" -eq 1 ] || [ "$SESSION_SEARCH" -eq 1 ] || [ "$COMPACTION_JOBS" -eq 1 ]; then
  HAS_PATCH=1
fi

if [ "$HAS_PATCH" -eq 1 ] && command -v jq >/dev/null 2>&1; then
  BASE="${OPENCODE_CONFIG_CONTENT:-}"
  [ -n "$BASE" ] || BASE='{}'
  if MERGED="$(printf '%s' "$BASE" | jq -ce \
    --arg model "$MODEL_SPEC" \
    --arg agent "$AGENT" \
    --arg codemode "$CODEMODE" \
    --argjson todo "$TODO" \
    --argjson sessionSearch "$SESSION_SEARCH" \
    --argjson compactionJobs "$COMPACTION_JOBS" '
      select(type == "object")
      | (if $model != "" then .model = $model else . end)
      | (if $agent != "" then
           .default_agent = $agent
           | (if $model != "" then
                .agents = ((.agents // {}) | .[$agent] = ((.[$agent] // {}) + {model: $model}))
              else . end)
         else . end)
      | (if $codemode == "full" then
           .experimental = ((.experimental // {}) + {full_codemode: true})
         elif $codemode == "repl" then
           .experimental = ((.experimental // {}) + {full_codemode: true, codemode_repl: true})
         elif $codemode == "agents" then
           .experimental = ((.experimental // {}) + {full_codemode: true, codemode_repl: true, codemode_agents: true})
         else . end)
      | (if $todo == 1 then .experimental = ((.experimental // {}) + {todo: true}) else . end)
      | (if $sessionSearch == 1 then .experimental = ((.experimental // {}) + {sqlite_fts: true}) else . end)
      | (if $compactionJobs == 1 then .experimental = ((.experimental // {}) + {compaction_jobs: true}) else . end)
    ' 2>/dev/null)"; then
    export OPENCODE_CONFIG_CONTENT="$MERGED"
  fi
fi

exec opencode2 --standalone "$@"
