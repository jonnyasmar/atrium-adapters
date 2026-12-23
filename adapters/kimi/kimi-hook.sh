#!/usr/bin/env bash
# The environment can hand bash any option: under errexit a refusal would end
# this script before it was printed.
set +e +o posix
set -uo pipefail

NORMALIZER_EVENT="${1:-}"
ATRIUM_EVENT="${2:-$NORMALIZER_EVENT}"
# A chat pane's tool call is read by the guard itself (ask_guard).
[[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" && "$NORMALIZER_EVENT" == "pre-tool-use" ]] || PAYLOAD="$(cat 2>/dev/null || true)"

if [[ -z "${ATRIUM_PANE_ID:-}" ]]; then
  [[ "$NORMALIZER_EVENT" == "user-prompt-submit" ]] && printf '{}\n'
  exit 0
fi

if [[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" && "$NORMALIZER_EVENT" != "pre-tool-use" ]]; then
  [[ "$NORMALIZER_EVENT" == "user-prompt-submit" ]] && printf '{}\n'
  exit 0
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>, so
# `..` can lead there; the data dir is cut from the path as text.
case "$DIR" in
  */adapters/.managed/*/generations/*) DATA_DIR="${DIR%/adapters/.managed/*}" ;;
  *) DATA_DIR="${DIR%/*/*}" ;;
esac
SHARED="${ATRIUM_DATA_DIR:-$DATA_DIR}/adapters/shared"
case "$(basename "$DATA_DIR")" in
  .atrium-dev*) DEFAULT_CLI="$DATA_DIR/bin/atrium-dev" ;;
  *) DEFAULT_CLI="$DATA_DIR/bin/atrium" ;;
esac
ATRIUM_CLI="${ATRIUM_CLI_PATH:-$DEFAULT_CLI}"
[[ -x "$ATRIUM_CLI" ]] || ATRIUM_CLI="atrium"

# ask_guard <adapter> <refusal, %s for the reason>: sets GUARD to the refusal, or
# to nothing. The same in every adapter whose guard is asked by its hook script.
ask_guard() {
  local code
  if [ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ]; then
    # The guard is all a chat pane needs the payload for, so guard-hook.sh reads
    # it, and refuses when it never ends.
    GUARD="$(
      ATRIUM_CLI_PATH="$ATRIUM_CLI"
      . "$SHARED/guard-hook.sh" "$1" 2>/dev/null
    )"
    code=$?
    # It could not start, so the payload is still unread.
    [ "$code" = 10 ] || [ "$code" -gt 128 ] || PAYLOAD="$(cat 2>/dev/null)"
  else
    # Not <<<: that can need a temporary file, and a full disk has no room. And
    # no pipefail: a guard that stops reading early has still answered.
    GUARD="$(
      set +o pipefail
      ATRIUM_CLI_PATH="$ATRIUM_CLI"
      printf '%s' "$PAYLOAD" 2>/dev/null | { . "$SHARED/guard-hook.sh" "$1" 2>/dev/null; }
    )"
    code=$?
  fi
  if [ "$code" != 10 ] && [ "$code" -le 128 ]; then
    # That file is missing or damaged, or can't wait here. Ask directly, with
    # perl to keep the time where there is a perl. (Its own child: on Windows an
    # alarm doesn't outlive an exec.)
    GUARD="$(
      set +o pipefail
      printf '%s' "$PAYLOAD" 2>/dev/null \
        | perl -e '
            defined($p = fork) or exit 127;
            $p or exec(@ARGV) or exit 127;
            $SIG{ALRM} = sub { kill 9, $p; exit 142 };
            alarm 4;
            waitpid $p, 0;
            exit($? & 127 ? 128 + ($? & 127) : $? >> 8)
          ' "$ATRIUM_CLI" guard check --adapter "$1" 2>/dev/null
    )"
    code=$?
    [ "$code" != 127 ] || GUARD="$(printf '%s' "$PAYLOAD" | "$ATRIUM_CLI" guard check --adapter "$1" 2>/dev/null)"
  fi
  # Killed, by the alarm or anything else: no answer is a refusal.
  [ "$code" -le 128 ] || printf -v GUARD "$2" \
    "atrium could not check this for safety within 4 seconds, so it did not run. This computer is probably very busy. Wait a moment, then try the same thing again."
  case "$GUARD" in "{"*) ;; *) GUARD="" ;; esac
}

# Catastrophic-command guard, in terminal and chat panes alike, before anything
# that can fail or take time. guard-hook.sh prints kimi's refusal for a command
# that could erase /, the home folder, system folders or a disk, and for one the
# guard has not answered about in 4 seconds: kimi runs the call when a hook
# overruns its limit (ATR-6692). Only a JSON object refuses, so an atrium CLI
# from before `guard`, whose usage error goes to stderr, never blocks a command.
if [[ "$NORMALIZER_EVENT" == "pre-tool-use" ]]; then
  ask_guard kimi '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}'
  [[ -z "$GUARD" ]] || printf '%s\n' "$GUARD"
  [[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ]] || exit 0
fi

debug() {
  [[ "${ATRIUM_HOOK_DEBUG:-0}" == "0" ]] && return 0
  printf '%s %s %s\n' "$(date -u +%FT%TZ)" "$NORMALIZER_EVENT" "$1" >>"${TMPDIR:-/tmp}/atrium-kimi-hooks.log"
}

debug "stdin=$(printf '%s' "$PAYLOAD" | head -c 2000)"

case "$NORMALIZER_EVENT" in
  session-start)
    printf '%s' "$PAYLOAD" | "$DIR/inject-context.sh" --reset >/dev/null 2>&1 || true
    ;;
  session-end)
    printf '%s' "$PAYLOAD" | "$DIR/inject-context.sh" --cleanup >/dev/null 2>&1 || true
    ;;
esac

emit() {
  printf '%s' "$PAYLOAD" \
    | "$DIR/normalize-hook-payload.sh" "$NORMALIZER_EVENT" 2>/dev/null \
    | "$ATRIUM_CLI" hook emit "$ATRIUM_EVENT" \
        --adapter kimi --pane-id "$ATRIUM_PANE_ID" --json >/dev/null 2>&1 || true
}
# A refusal counts only if this ends in time, so reporting it must not hold it.
if [[ -n "${GUARD:-}" ]]; then
  emit </dev/null >/dev/null 2>&1 &
  exit 0
fi
emit

debug "emit=$ATRIUM_EVENT"

if [[ "$NORMALIZER_EVENT" == "user-prompt-submit" ]]; then
  printf '%s' "$PAYLOAD" | "$DIR/inject-context.sh"
fi

exit 0
