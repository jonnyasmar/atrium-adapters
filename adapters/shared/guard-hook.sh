#!/usr/bin/env bash
# guard-hook.sh <adapter> — the catastrophic-command guard with a deadline.
#
# Agents go ahead with a tool call when a hook overruns its own limit, so a busy
# computer could switch the guard off (ATR-6680, ATR-6692). This refuses instead when `atrium guard check` has no answer
# after 4 seconds. The hook's own limit must stay well above that: 15 seconds.
# <adapter> picks the shape of the refusal, here and in `atrium guard check`.
# A call that can't run a command (a file read, an edit, a search) goes ahead
# without starting the guard.
#
# Run it, or source it from bash to save a process. Its status says what is
# left for the caller to do:
#   10        answered: any refusal is on stdout, so nothing
#   13        the guard ran and failed (Codex only): block the call
#   over 128  something killed this, maybe with the input read: block the call
#   else      this file is missing, empty or damaged, or has no way to wait
#             here, and the hook's input is still unread: call
#             `atrium guard check` directly
# So once the input may have been read, never end without 10 or 13: a second
# check would see an empty input and allow anything.
#
# antigravity/agy-hook-entry.sh has the same deadline inline, because it has
# the payload in hand and answers every event itself.

# The environment can hand bash any option (SHELLOPTS, POSIXLY_CORRECT). Under
# errexit the `read` below would end this script, and POSIX mode can't even
# parse the lines that follow, so this comes before them.
set +eu +o posix

# One group, so a file cut short is a syntax error before anything has run.
{
  # `< <(…)` needs a few free descriptors and /dev/fd, which a sandbox can
  # withhold. Failing there would look like a guard that never answers, for
  # every call, so try both first, without a process or a byte of the input.
  # (Not as `if ! …`: bash 3.2 ignores the `!` when a redirection fails.)
  { :; } 2>/dev/null 4<&0 5</dev/null 6</dev/null 7</dev/null 8</dev/fd/5 \
    || return 1 2>/dev/null || exit 1

  atrium_guard_cli="${ATRIUM_CLI_PATH:-atrium}"

  # Reads up to 8 KB of the payload; `read` succeeds only when it stopped before
  # the end. A read that times out returns over 128, or in bash 3.2, the Mac's,
  # returns 1 as at the end of the input but leaves the variable alone, which is
  # what the preset is for.
  atrium_guard_status=10
  atrium_guard_input="waiting"
  atrium_guard_rest=""
  atrium_guard_answer="waiting"
  exec 4<&0
  IFS= read -r -d '' -n 8192 -t 4 atrium_guard_input <&4
  case $? in
    0) atrium_guard_rest=yes ;;
    1)
      # The guard takes a command only from a "command" or "cmd" key (atrium-cli,
      # commands/guard/payload.rs), so a payload with neither can't be refused.
      # The input may be JSON inside a string, where a quote is \", and an
      # escape could spell the key another way. A tool's name proves nothing:
      # a command can hold the text "tool_name":"Read". Anything that isn't
      # plainly one whole object goes to the guard.
      case "$atrium_guard_input" in
        *'command"'* | *'command\'* | *'cmd"'* | *'cmd\'* | *'\u'*) ;;
        '{'*'}' | '{'*$'}\n') return 10 2>/dev/null || exit 10 ;;
      esac
      ;;
    *) atrium_guard_input="waiting" ;;
  esac

  # Becomes the guard, reading the payload. <<< may need a temporary file, and a
  # full disk has no room: try it first, or Codex shows bash's complaint.
  atrium_guard_exec() {
    [ -z "$atrium_guard_rest" ] && { :; } 2>/dev/null <<<"$atrium_guard_input" \
      && exec "$atrium_guard_cli" guard check --adapter "$1" <<<"$atrium_guard_input"
    exec "$atrium_guard_cli" guard check --adapter "$1" < <(
      printf '%s' "$atrium_guard_input"
      [ -z "$atrium_guard_rest" ] || exec cat <&4 2>/dev/null
    )
  }

  # Prints the guard's answer. A failing guard says nothing in Claude Code and
  # Grok: an atrium from before `guard` must never block a call. Codex's hook
  # has always blocked on one, so there the status counts, and seeing it takes
  # a shell that waits for the guard, and stops it when it is told to stop. (By
  # USR1: bash can't trap a TERM that its parent ignores.)
  atrium_guard_ask() {
    if [ "$1" = codex ]; then
      trap 'kill -9 $! 2>/dev/null; exit' USR1
      atrium_guard_exec codex &
      wait $! || printf 'guard-failed'
    else
      exec 2>/dev/null
      atrium_guard_exec "$1"
    fi
  }

  # With no payload in 4 seconds there is nothing to ask about: refuse.
  atrium_guard_read=1
  if [ "$atrium_guard_input" != waiting ]; then
    IFS= read -r -d '' -t 4 atrium_guard_answer < <(atrium_guard_ask "$1")
    atrium_guard_read=$?
  fi
  if [ "$atrium_guard_read" -gt 128 ] || [ "$atrium_guard_answer" = "waiting" ]; then
    # $! is the guard itself, or for Codex the shell waiting for it.
    if [ "$1" = codex ]; then kill -USR1 $! 2>/dev/null; else kill -9 $! 2>/dev/null; fi
    atrium_guard_answer="atrium could not check this for safety within 4 seconds, so it did not run. This computer is probably very busy. Wait a moment, then try the same thing again."
    # The shapes `deny_envelope` in commands/guard/payload.rs prints.
    case "$1" in
      grok) atrium_guard_answer="{\"decision\":\"deny\",\"reason\":\"$atrium_guard_answer\"}" ;;
      goose | hermes) atrium_guard_answer="{\"decision\":\"block\",\"reason\":\"$atrium_guard_answer\"}" ;;
      cursor-agent) atrium_guard_answer="{\"permission\":\"deny\",\"user_message\":\"$atrium_guard_answer\",\"agent_message\":\"$atrium_guard_answer\"}" ;;
      copilot) atrium_guard_answer="{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"$atrium_guard_answer\"}" ;;
      *) atrium_guard_answer="{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"$atrium_guard_answer\"}}" ;;
    esac
  fi

  case "$atrium_guard_answer" in
    *guard-failed) atrium_guard_status=13 ;;
    ?*) printf '%s\n' "${atrium_guard_answer%$'\n'}" ;;
  esac
  # `return` ends a sourced file and fails in one that was run.
  return "$atrium_guard_status" 2>/dev/null || exit "$atrium_guard_status"
}
