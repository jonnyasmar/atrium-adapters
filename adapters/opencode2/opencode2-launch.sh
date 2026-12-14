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

# The TUI reads the remembered per-model variant from
# $XDG_STATE_HOME/opencode/model.json ahead of OPENCODE_CONFIG_CONTENT, and 2.x
# has no --model/--variant flag. So the requested effort wins through a private
# per-launch state home holding COPIES of model.json and kv.json with
# variant[model] set. Nothing is symlinked: the TUI appends to / deletes state
# files, and those writes must never reach the user's real state. What the
# session loses: prompt history, prompt media, locks, pty and service
# registration state (prompt history of a launch is not carried back).
# The real state home rides in ATRIUM_OC2_REAL_XDG_STATE_HOME (empty = unset)
# so a nested launch, or a tool that wants it, resolves the real one.
# Needs jq; without it the config-only behaviour stays.
VAR_MODEL="${MODEL%%#*}"
VAR_EFFORT="$EFFORT"
if [ -z "$VAR_EFFORT" ] && [[ "$MODEL" == *"#"* ]]; then
  VAR_EFFORT="${MODEL#*#}"
fi
if [ -n "$VAR_MODEL" ] && [ -n "$VAR_EFFORT" ] && command -v jq >/dev/null 2>&1; then
  if [ "${ATRIUM_OC2_REAL_XDG_STATE_HOME+set}" = set ]; then
    REAL_HOME_STATE="$ATRIUM_OC2_REAL_XDG_STATE_HOME"
  else
    REAL_HOME_STATE="${XDG_STATE_HOME-}"
  fi
  REAL_STATE="${REAL_HOME_STATE:-$HOME/.local/state}/opencode"
  POOL="${TMPDIR:-/tmp}"
  POOL="${POOL%/}/atrium-opencode2-state-$(id -u)"
  if mkdir -p -m 700 "$POOL" 2>/dev/null; then
    for d in "$POOL"/*/; do
      [ -f "${d}pid" ] || continue
      p="$(cat "${d}pid" 2>/dev/null || true)"
      case "$p" in ''|*[!0-9]*) continue ;; esac
      kill -0 "$p" 2>/dev/null || rm -rf "${d:?}"
    done
    if PRIV_ROOT="$(mktemp -d "$POOL/s.XXXXXXXX" 2>/dev/null)" && mkdir -m 700 "$PRIV_ROOT/opencode"; then
      [ ! -f "$REAL_STATE/kv.json" ] || cp "$REAL_STATE/kv.json" "$PRIV_ROOT/opencode/kv.json" 2>/dev/null || true
      SRC='{}'
      [ ! -f "$REAL_STATE/model.json" ] || SRC="$(cat "$REAL_STATE/model.json" 2>/dev/null || echo '{}')"
      if printf '%s' "$SRC" | jq -ce --arg m "$VAR_MODEL" --arg e "$VAR_EFFORT" \
           'select(type == "object") | .variant = ((.variant // {}) + {($m): $e})' \
           >"$PRIV_ROOT/opencode/model.json.tmp" 2>/dev/null \
         && mv "$PRIV_ROOT/opencode/model.json.tmp" "$PRIV_ROOT/opencode/model.json"; then
        printf '%s' "$$" >"$PRIV_ROOT/pid"
        export ATRIUM_OC2_REAL_XDG_STATE_HOME="$REAL_HOME_STATE"
        export XDG_STATE_HOME="$PRIV_ROOT"
      else
        rm -rf "${PRIV_ROOT:?}"
      fi
    fi
  fi
fi

exec opencode2 --standalone "$@"
