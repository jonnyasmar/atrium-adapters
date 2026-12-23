#!/usr/bin/env bash
# The environment can hand bash any option: under errexit a refusal would end
# this script before it was printed.
set +e +o posix
set -uo pipefail
[ -n "${ATRIUM_PANE_ID:-}" ] || exit 0
# The pane's env names its atrium instance; arguments after the event come
# from configs older atrium releases wrote and are ignored.
export ATRIUM_DATA_DIR="${ATRIUM_DATA_DIR:-$HOME/.atrium}"
export ATRIUM_CLI_PATH="${ATRIUM_CLI_PATH:-atrium}"
event="${1:-}"
ATRIUM_CLI="$ATRIUM_CLI_PATH"
SHARED="$ATRIUM_DATA_DIR/adapters/shared"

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
# that can fail or take time. guard-hook.sh prints Copilot's refusal for a command
# that could erase /, the home folder, system folders or a disk, and for one the
# guard has not answered about in 4 seconds: Copilot runs the call when a hook
# overruns its limit (ATR-6692). Only a JSON object refuses, so an atrium CLI
# from before `guard`, whose usage error goes to stderr, never blocks a command.
GUARD=""
if [ "$event" = preToolUse ]; then
  [ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || PAYLOAD="$(cat)"
  ask_guard copilot '{"permissionDecision":"deny","permissionDecisionReason":"%s"}'
  [ -z "$GUARD" ] || printf '%s\n' "$GUARD"
fi

[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || exit 0
adapter_dir="${ATRIUM_DATA_DIR}/adapters/copilot"
[ -f "$adapter_dir/hooks.py" ] || exit 0
if [ -n "$GUARD" ]; then
  # The refusal is the hook's answer, and counts only if this ends in time: the
  # activity emit still goes out, but nothing waits for it.
  {
    printf '%s' "$PAYLOAD" | bash "$adapter_dir/run-python.sh" "$adapter_dir/hooks.py" emit "$event"
  } </dev/null >/dev/null 2>&1 &
elif [ "$event" = preToolUse ]; then
  printf '%s' "$PAYLOAD" | bash "$adapter_dir/run-python.sh" "$adapter_dir/hooks.py" emit "$event" || printf '{}\n'
else
  bash "$adapter_dir/run-python.sh" "$adapter_dir/hooks.py" emit "$event" || printf '{}\n'
fi
# Copilot's preToolUse is fail-closed on a nonzero exit. An unavailable
# atrium bridge must never deny a tool or grant additional permissions.
exit 0
