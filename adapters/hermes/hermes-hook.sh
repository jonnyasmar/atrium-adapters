#!/usr/bin/env bash
# hermes-hook.sh — atrium activity bridge for Hermes shell hooks.
#
# Hermes runs shell-hook commands WITHOUT a shell (`shlex.split` +
# `subprocess.run(..., shell=False)`), so the config.yaml entry must be a
# single executable + args — no inline pipelines or env-var expansion. This
# wrapper is that executable. Hermes invokes it as:
#
#     hermes-hook.sh <hermes_event>
#
# with the native hook payload on stdin. We translate the Hermes event to the
# atrium event(s), normalize the payload to atrium's contract, and forward it
# to `atrium hook emit`. We print a no-op `{}` (or, for pre_tool_call, the
# catastrophic-command guard's block decision) and ALWAYS exit 0 — a CLI
# failure must never break the agent's turn.
# The environment can hand bash any option: under errexit a refusal would end
# this script before it was printed.
set +e +o posix
set -uo pipefail

HERMES_EVENT="${1:-}"

# Only report activity when running inside an atrium pane. Hermes shell hooks
# live in the machine-wide config.yaml, so EVERY hermes process fires them — the
# messaging gateway daemon, cron jobs, `hermes -z` oneshots, manual runs. atrium
# injects ATRIUM_PANE_ID only into its panes, so its absence means this hermes
# was not launched by atrium and has no pane to attribute activity to. Without
# this gate those external processes emit phantom events onto atrium's hermes
# panes. Print the no-op stdout hermes expects and exit cleanly.
if [ -z "${ATRIUM_PANE_ID:-}" ]; then
  printf '{}\n'
  exit 0
fi

# Chat-sidecar sessions get activity from the chat runtime's turn bridge —
# engine-side lifecycle emits double-feed the activity card and (with no
# settling stop behind them) wedge it in "working". Hermes ignores stdout
# for those events, so the plain early exit is safe. pre_tool_call still runs
# the guard below.
if [ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ] && [ "$HERMES_EVENT" != "pre_tool_call" ]; then
  printf '{}\n'
  exit 0
fi

# Self-locate. The adapter dir is this script's dir; the atrium data dir is two
# levels up (<data-dir>/adapters/hermes/). Deriving the CLI from our own
# location means one fixed config.yaml entry resolves to whichever atrium
# instance owns this install, with no install-time rewriting. $ATRIUM_CLI_PATH
# from the pane env still wins at fire time when present.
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
  *)            DEFAULT_CLI="$DATA_DIR/bin/atrium" ;;
esac
ATRIUM_CLI="${ATRIUM_CLI_PATH:-}"
if [ -z "$ATRIUM_CLI" ] || [ ! -x "$ATRIUM_CLI" ]; then
  if [ -x "$DEFAULT_CLI" ]; then ATRIUM_CLI="$DEFAULT_CLI"; else ATRIUM_CLI="atrium"; fi
fi
NORMALIZE="$DIR/normalize-hook-payload.sh"

# A chat pane's payload is read by the guard itself (ask_guard).
[ -n "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || PAYLOAD="$(cat)"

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
# that can fail or take time. guard-hook.sh prints Hermes's refusal for a command
# that could erase /, the home folder, system folders or a disk, and for one the
# guard has not answered about in 4 seconds: Hermes runs the call when a hook
# overruns its limit (ATR-6692). Only a JSON object refuses, so an atrium CLI
# from before `guard`, whose usage error goes to stderr, never blocks a command.
if [ "$HERMES_EVENT" = "pre_tool_call" ]; then
  ask_guard hermes '{"decision":"block","reason":"%s"}'
  [ -n "$GUARD" ] || [ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || GUARD='{}'
  [ -z "$GUARD" ] || printf '%s\n' "$GUARD"
  [ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || exit 0
fi

emit() {
  local atrium_event="$1"
  printf '%s' "$PAYLOAD" \
    | "$NORMALIZE" "$atrium_event" 2>/dev/null \
    | "$ATRIUM_CLI" hook emit "$atrium_event" \
        --adapter hermes --pane-id "${ATRIUM_PANE_ID:-}" --json >/dev/null 2>&1 || true
}

# A refusal counts only if this ends in time, so reporting it must not hold it.
if [ -n "${GUARD:-}" ]; then
  emit pre-tool-use </dev/null >/dev/null 2>&1 &
  exit 0
fi

case "$HERMES_EVENT" in
  on_session_start)
    emit session-start
    ;;
  pre_llm_call)
    # on_session_start does NOT fire on resumed sessions, so re-emit
    # session-start here (atrium dedupes) to register resumed panes, then
    # forward the user prompt.
    emit session-start
    emit user-prompt-submit
    ;;
  pre_tool_call)
    emit pre-tool-use
    ;;
  post_tool_call)
    emit post-tool-use
    ;;
  post_llm_call)
    emit stop
    ;;
esac

printf '{}\n'
exit 0
