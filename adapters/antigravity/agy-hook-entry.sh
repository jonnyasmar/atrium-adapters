#!/usr/bin/env bash
# agy-hook-entry.sh — single entry point for every atrium hook agy fires.
#
# WHY A SCRIPT AND NOT AN INLINE COMMAND (2026-09-07):
#   The agy CLI (Go) runs hook commands through a shell, so an inline
#   one-liner worked. The Antigravity ACP SERVER (Python) does not — it
#   splits the command on whitespace and execs argv directly. An inline
#   command therefore fails with
#     hooks.py:84 Failed to run hook command '...'
#     hooks.py:768 External hook 'atrium' failed to execute.
#   and, because PreToolUse treats missing stdout as DENY, every single
#   tool call in an ACP chat session is blocked. Verified by driving the
#   real ACP server: with an inline command the tool is denied; with this
#   script the same prompt runs `echo` and returns exit_code 0.
#
#   A bare `<path> <event>` command works under BOTH (a shell runs it
#   fine; bare exec splits it into argv correctly), so this is the only
#   shape compatible with the CLI and the ACP server at once.
#
# Usage: agy-hook-entry.sh <session-start|pre-tool-use|post-tool-use|stop>
#
# Contract per event is agy's, not atrium's:
#   PreToolUse  stdout MUST be {"decision":"allow"} or the call is denied.
#   Stop/PostToolUse stdout {} .
#   PreInvocation stdout is an optional injectSteps envelope.
# Every path exits 0. A hook that fails or overruns its limit does NOT stop the
# tool call: agy logs it and runs the command (1.6.2, seen live and in its
# docs), so a refusal only counts if it is printed in time.

set -uo pipefail

EVENT="${1:-}"

# What agy needs back when atrium has nothing to say.
answer() {
  case "$EVENT" in
    post-tool-use | session-start | stop) printf '{}\n' ;;
    # Also an unknown event: agy denies a tool call without an explicit allow,
    # and an atrium bug must not brick the user's agent.
    *) printf '{"decision":"allow"}\n' ;;
  esac
}

# The hook config is global, so this also runs for agy sessions with no atrium
# pane (started outside atrium). Nothing can be attributed there.
if [ -z "${ATRIUM_PANE_ID:-}" ]; then
  answer
  exit 0
fi

# Every tool call an agent makes runs this script twice, so what it costs is
# processes: one jq shapes the payload and one CLI call sends it. Keep string
# work in bash builtins; `$(…)`, `a | b` and `date` each start a process.
# scripts/measure-hook-processes.py counts them.

# This script lives at <data-dir>/adapters/antigravity. The path is cut as text
# because <data-dir>/adapters/antigravity can be a symlink. Windows may name the
# script with backslashes.
SCRIPT_DIR="${BASH_SOURCE[0]//\\//}"
SCRIPT_DIR="${SCRIPT_DIR%/*}"
case "$SCRIPT_DIR" in
  /* | [A-Za-z]:/*) ;;
  *) SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
esac
# Runtime env wins when agy passes it through; the derived value covers the
# sanitized-env case.
DATA_DIR="${ATRIUM_DATA_DIR:-${SCRIPT_DIR%/*/*}}"

CLI="${ATRIUM_CLI_PATH:-}"
if [ -z "$CLI" ] || [ ! -x "$CLI" ]; then
  CLI="atrium"
  # The channel's binary is named after it (atrium, atrium-dev, atrium-beta);
  # there is exactly one in the data dir's bin/.
  for candidate in "$DATA_DIR"/bin/*; do
    if [ -x "$candidate" ]; then
      CLI="$candidate"
      break
    fi
  done
fi

# ATRIUM_HOOK_DEBUG=1 logs each event and the CLI's errors. Off by default: a
# line costs a process, and the log holds what the user typed.
LOG_FILE="/dev/null"
[ "${ATRIUM_HOOK_DEBUG:-0}" = "0" ] || LOG_FILE="/tmp/atrium-agy-hooks.log"

log() {
  [ "$LOG_FILE" != "/dev/null" ] || return 0
  printf '[%s] [pane=%s] %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ATRIUM_PANE_ID" "$*" \
    >>"$LOG_FILE" 2>/dev/null || true
}

# emit <atrium event name> <normalized payload>
emit() {
  "$CLI" hook emit "$1" --adapter antigravity --pane-id "$ATRIUM_PANE_ID" --json \
    >/dev/null 2>>"$LOG_FILE" <<<"$2"
  log "$1 emit rc=$?"
}

# Pull in the payload helpers. Everything they do is reporting: without them agy
# still gets its answer, and the guard below never needs them.
helpers() {
  # shellcheck source=normalize-hook-payload.sh
  . "$SCRIPT_DIR/normalize-hook-payload.sh"
}

# report_tool: tell atrium about the tool call agy is about to make.
report_tool() {
  helpers || return 0
  agy_normalize pre-tool-use
  [ "$agy_child" = true ] || emit pre-tool-use "$normalized"
}

# In a chat, atrium's chat runtime reports every prompt, tool call and turn end
# itself. A second turn end from here would arrive first and win, without what
# only the runtime knows (background work, who the turn was for, the whole
# reply). What a chat needs from this script is the guard, and one session-start
# a turn: that is how the spend of an agy run inside another chat is found.
CHAT="${ATRIUM_CHAT_SDK_HOOKS:-}"
if [ -n "$CHAT" ]; then
  case "$EVENT" in
    post-tool-use | stop)
      answer
      exit 0
      ;;
  esac
fi

# Read stdin without starting a process. bash reads a pipe one byte at a time, so
# past the first 8 KB cat takes over. `read` succeeds only when it stopped before
# the end of the input. (The normalizer has the same lines for its own use.)
payload=""
if IFS= read -r -d '' -n 8192 payload; then
  payload="$payload$(exec cat)"
fi
log "$EVENT stdin=${payload:0:400}"

# Catastrophic-command guard, before anything that can fail or take time:
# `atrium guard check` prints agy's deny for a command that could erase /, the
# home folder, system folders or a disk, and nothing otherwise. Only a JSON
# object counts; an atrium CLI from before `guard` prints its usage error to
# stderr, which is dropped, so the explicit allow below still goes out.
if [ "$EVENT" = "pre-tool-use" ] && [[ "$payload" == *run_command* ]]; then
  # No answer 4 s after this script began is a refusal: past its own limit
  # (15 s, hooks.sh) agy would run the command unchecked. A `read` that times
  # out returns over 128, or in bash 3.2 leaves $guard as it was.
  #
  # The second exec runs only when the first could not: <<< needs a temporary
  # file for a long payload, and a full disk has no room for one. Both exec, so
  # $! is the guard itself; and stderr is dropped for the whole subshell, because
  # agy waits for everyone who holds its end.
  guard="waiting"
  IFS= read -r -d '' -t "$((SECONDS < 3 ? 4 - SECONDS : 1))" guard < <(
    exec 2>/dev/null
    exec "$CLI" guard check --adapter antigravity <<<"$payload"
    exec "$CLI" guard check --adapter antigravity < <(printf '%s' "$payload")
  )
  if [ $? -gt 128 ] || [ "$guard" = "waiting" ]; then
    kill -9 $! 2>/dev/null
    guard='{"decision":"deny","reason":"atrium could not check this command for safety within 4 seconds, so it did not run. This computer is probably very busy. Wait a moment, then try the same command again."}'
  fi
  case "$guard" in
    "{"*)
      # Answer before reporting: nothing may hold a refusal up.
      log "pre-tool-use refused by the guard"
      printf '%s\n' "${guard%$'\n'}"
      # The exec is the whole background shell letting go of agy's pipes.
      [ -n "$CHAT" ] || {
        exec </dev/null >/dev/null 2>&1
        report_tool
      } &
      exit 0
      ;;
  esac
fi

if [ "$EVENT" = "pre-tool-use" ]; then
  [ -n "$CHAT" ] || report_tool
  answer
  exit 0
fi

if ! helpers; then
  answer
  exit 0
fi

# A subagent (agy's built-in agent() calls, a workflow's workers) is a child
# conversation in the same agy process, so it inherits this pane's
# ATRIUM_PANE_ID. Its lifecycle is not the pane's: its fullyIdle Stop ended
# the parent pane's turn while the parent was still waiting on it, and atrium
# announced "Agent finished" for a pane that was still working
# (atrium-issues#260). Nothing from a child ($agy_child) is emitted for the
# pane; agy still gets its per-event answer and the command guard.
case "$EVENT" in
  post-tool-use)
    agy_normalize post-tool-use
    [ "$agy_child" = true ] || emit post-tool-use "$normalized"
    answer
    ;;

  session-start)
    # PreInvocation fires for EVERY model call, so a single user turn
    # produces several; invocationNum counts them from 0 in each turn.
    # session-start is idempotent atrium-side, but user-prompt-submit means
    # "new turn" and clears recentToolCalls — emitting it on a continuation
    # wipes tool history mid-turn.
    # A child gets no pane context either: it is not the pane's agent.
    #
    # In a chat the turn's first call says which session this is, and that is all.
    continuation='"invocationNum"[[:space:]]*:[[:space:]]*[1-9]'
    if [ -n "$CHAT" ] && [[ "$payload" =~ $continuation ]]; then
      answer
      exit 0
    fi
    agy_normalize session-start
    if [ "$agy_child" != true ]; then
      emit session-start "$normalized"
      if [ "$agy_inv" = "0" ] && [ -z "$CHAT" ]; then
        emit user-prompt-submit "${agy_extra:-$normalized}"
      fi
    fi
    if [ "$agy_child" = true ] || [ "$agy_inv" != "0" ] || [ -n "$CHAT" ]; then
      answer
      exit 0
    fi
    # inject-context.sh owns stdout here (agy's injectSteps envelope) and always
    # exits 0, so it can take over this process.
    ATRIUM_CLI_PATH="$CLI" ATRIUM_DATA_DIR="$DATA_DIR" \
      exec bash "$SCRIPT_DIR/inject-context.sh" 2>>"$LOG_FILE" <<<"$payload"
    answer
    ;;

  stop)
    # Stop fires after every tool-execution sub-loop; only `fullyIdle`
    # marks the turn genuinely finished. Without the gate the activity
    # card bounces between active and waiting several times per turn.
    # The text match only spares the busy case a jq; $agy_idle decides.
    idle='"fullyIdle"[[:space:]]*:[[:space:]]*true'
    if [[ "$payload" =~ $idle ]]; then
      agy_normalize stop
      if [ "$agy_idle" = true ] && [ "$agy_child" != true ]; then
        agy_add_reply
        emit stop "$normalized"
      fi
    fi
    answer
    ;;

  *)
    log "unknown event '$EVENT'"
    answer
    ;;
esac

exit 0
