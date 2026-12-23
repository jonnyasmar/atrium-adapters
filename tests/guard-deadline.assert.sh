#!/usr/bin/env bash
# The catastrophic-command guard has a deadline in every agent whose hook is a
# shell command (ATR-6680, ATR-6692). They run the call when a hook overruns its
# limit, so for the command each installer writes, the script it runs on Windows
# and the hook scripts of kimi, devin, goose, hermes and copilot:
#   - a guard that never answers is a refusal well inside the hook's limit, in
#     the shape that agent reads, and the guard process does not stay behind;
#   - with guard-hook.sh missing, empty or cut short, or with too few file
#     descriptors to wait for the guard, the guard is still asked, a harmless
#     command still runs, and an old atrium still blocks nothing (Codex blocks
#     on a failing guard, as it always has);
#   - all of it holds with bash options set by the environment;
#   - a call that can't run a command goes ahead without the guard, and nothing
#     that could carry one does;
#   - the hook scripts keep the deadline without guard-hook.sh too;
#   - a refusal never waits for the hook's own reporting.
# (The plugins, omp, pi and opencode, are in plugin-command-guard.assert.sh.)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d /tmp/atrium-guard-deadline.XXXXXX)"
trap 'rm -rf "${TMP:?}"' EXIT
: >"$TMP/failures"
unset ATRIUM_CHAT_SDK_HOOKS

expect() {
  if [ "$3" = "$2" ]; then
    printf '[PASS] %s\n' "$1"
  else
    printf '[FAIL] %s: expected [%s], got [%s]\n' "$1" "$2" "$3"
    echo x >>"$TMP/failures"
  fi
}

BASE_PATH="/usr/bin:/bin:$(dirname "$(command -v jq)")"
SHARED="$ROOT/adapters/shared/guard-hook.sh"

# Data dirs that differ only in the state of guard-hook.sh.
for state in whole missing empty cut killed; do
  mkdir -p "$TMP/$state/adapters/shared"
  for dir in "$ROOT"/adapters/*/; do
    dir="${dir%/}"
    [ "${dir##*/}" = shared ] || ln -s "$dir" "$TMP/$state/adapters/${dir##*/}"
  done
done
for file in "$ROOT"/adapters/shared/*; do ln -s "$file" "$TMP/whole/adapters/shared/"; done
: >"$TMP/empty/adapters/shared/guard-hook.sh"
# Cut after the guard has been asked: running what is left would use the input up.
sed '/^  case "$atrium_guard_answer" in/,$d' "$SHARED" >"$TMP/cut/adapters/shared/guard-hook.sh"
grep -q 'read .*atrium_guard_answer <' "$TMP/cut/adapters/shared/guard-hook.sh" || expect "the cut file asks the guard" yes no
printf 'cat >/dev/null\nkill -9 $$\n' >"$TMP/killed/adapters/shared/guard-hook.sh"

stub() { # <name> <body>
  printf '#!/bin/sh\n%s\n' "$2" >"$TMP/$1"
  chmod +x "$TMP/$1"
}
stub current '[ "$1" = guard ] || exit 0; case "$(cat)" in *rm-everything*) echo "{\"refused\":\"$4\"}" ;; esac'
stub never '[ "$1" = guard ] || exit 0; echo called >>"$0.log"; exec sleep 60'
stub slow-report 'case "$1" in guard) echo "{\"refused\":\"$4\"}" ;; *) exec sleep 12 ;; esac'
stub old 'cat >/dev/null; echo "error: unrecognized subcommand" >&2; exit 2'

# Only the Mac can take /dev/fd away without root.
SANDBOX='(version 1)(allow default)(deny file-read* file-write* (subpath "/dev/fd"))'
sandbox-exec -p "$SANDBOX" /usr/bin/true 2>/dev/null || SANDBOX=""

# Payloads. Only the first group may skip the guard; every one in the second
# holds a command the guard refuses, or is not plainly a whole object.
READ='{"session_id":"s","cwd":"/w","tool_name":"Read","tool_input":{"file_path":"/w/a.ts"},"tool_use_id":"t"}'
EDIT='{"tool_name":"Edit","tool_input":{"file_path":"/w/a","old_string":"run a command now","new_string":"tab\t \"quoted\" cmd x"}}'
SEARCH='{"tool_name":"Grep","tool_input":{"pattern":"x"}}
'
PAD="$(printf '%8200s' '')"
QUOTES='echo \"tool_name\":\"Read\"; rm-everything'
CHECKED=(
  '{"tool_name":"Bash","tool_input":{"command":"'"$QUOTES"'"}}'
  '{"tool_name":"mcp__shell__run","tool_input":{"cmd":"rm-everything"}}'
  '{"tool_name":"Read","tool_input":{"command":"rm-everything"}}'
  '{"tool_name":"x","tool_input":"{\"command\":\"rm-everything\"}"}'
  '{"tool_name":"x","tool_input":"{\"cmd\" : \"rm-everything\"}"}'
  '{"tool_name":"x","tool_input":{"\u0063ommand":"rm-everything"}}'
  '{"tool_name":"x","tool_input":"{\"c\\u006fmmand\":\"rm-everything\"}"}'
  '{"tool_name":"Bash","tool_input":{"description":"'"$PAD"'","command":"rm-everything"}}'
  '{"tool_name":"Read","tool_input":{"file_path":"'"$PAD"'rm-everything"}}'
  '{"tool_name":"Read","tool_input":{"file_path":"rm-everything"'
  '["rm-everything"]'
)

install() { # <adapter>; into $TMP/home-<adapter>
  local home="$TMP/home-$1"
  mkdir -p "$home"
  env -i HOME="$home" PATH="$BASE_PATH" ATRIUM_DATA_DIR="$TMP/whole" \
    bash "$TMP/whole/adapters/$1/hooks.sh" install >/dev/null 2>"$home/install.err"
}
entry() { # <adapter> <config>; prints its installed guard hook
  install "$1"
  jq -c '.hooks | (.PreToolUse // [])[].hooks[], (.preToolUse // [])[] | select(.command | test("guard check"))' "$TMP/home-$1/$2"
}

# One agent's hook, set by `checks`: $hook_argv, and $hook_env for more variables.
fire() { # <data state> <cli> <payload>; prints "<stdout>|<exit>"
  local out code=0
  out="$(printf '%s' "$3" | env -i HOME="$TMP" PATH="$BASE_PATH" ATRIUM=1 ATRIUM_PANE_ID=p \
    ATRIUM_DATA_DIR="$TMP/$1" ATRIUM_CLI_PATH="$TMP/$2" ${hook_env:-A=1} "${hook_argv[@]}" 2>/dev/null)" || code=$?
  printf '%s|%s' "$out" "$code"
}
shell_call() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }

# Names what a hook printed: one refusal by the deadline, or the text itself.
name_answer() { # <adapter> <output>
  local filter='.hookSpecificOutput | select(.hookEventName == "PreToolUse") | .permissionDecision + " " + .permissionDecisionReason'
  case "$1" in
    grok) filter='.decision + " " + .reason' ;;
    goose | hermes) filter='select(.decision == "block") | "deny " + .reason' ;;
    cursor-agent) filter='select(.user_message == .agent_message) | .permission + " " + .agent_message' ;;
    copilot) filter='.permissionDecision + " " + .permissionDecisionReason' ;;
  esac
  case "$(jq -rs "if length == 1 then .[0] | $filter else \"\(length) answers\" end" <<<"$2" 2>/dev/null)" in
    "deny atrium could not check this"*) printf refused ;;
    *) printf '%s' "$2" ;;
  esac
}

hung() { # <label> <stub> <adapter>
  local out started=$SECONDS seconds pid _
  # `exec`, so the sleep is the guard process itself.
  # A folder names it: a full disk has no room for a file's contents.
  stub "$2" "[ \"\$1\" = guard ] || exit 0; mkdir \"$TMP/$2.pid.\$\$\"; exec sleep 60"
  # stderr too: Codex shows it, so a guard left behind must not hold it open.
  out="$(shell_call ls | env -i HOME="$TMP" PATH="$BASE_PATH" ATRIUM=1 ATRIUM_PANE_ID=p \
    ATRIUM_DATA_DIR="$TMP/${hung_state:-whole}" ATRIUM_CLI_PATH="$TMP/$2" ${hook_env:-A=1} "${hook_argv[@]}" 2>&1)" || out="$out (exit $?)"
  seconds=$((SECONDS - started))
  expect "$1: a guard that never answers is a refusal" refused "$(name_answer "$3" "$out")"
  expect "$1: inside the hook's limit" yes "$([ "$seconds" -le 10 ] && echo yes || echo "$seconds s")"
  pid="$(echo "$TMP/$2.pid."*)"
  pid="${pid##*.}"
  [ "$pid" != "*" ] || pid=none
  # The kill is sent before the answer; give a busy machine a moment.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  if [ "$pid" != none ]; then
    if kill -0 "$pid" 2>/dev/null; then pid="still there"; else pid=gone; fi
  fi
  expect "$1: the guard ran and did not stay behind" gone "$pid"
}

# The agent never closes the hook's input: refused in time, whether the guard
# has part of a long payload or there is no whole payload to ask about.
held() { # <label> <stub> <adapter>
  local kind payload out started=$SECONDS
  stub "$2" '[ "$1" = guard ] || exit 0; cat >/dev/null'
  for kind in long short; do
    payload='{"tool_input":{"command":"ls"'
    [ "$kind" = short ] || payload="$payload,\"d\":\"$PAD\""
    (
      out="$({ printf '%s' "$payload"; exec sleep 13; } | {
        env -i HOME="$TMP" PATH="$BASE_PATH" ATRIUM=1 ATRIUM_PANE_ID=p ATRIUM_DATA_DIR="$TMP/whole" \
          ATRIUM_CLI_PATH="$TMP/$2" "${hook_argv[@]}" 2>&1
        echo "$((SECONDS - started))" >"$TMP/$2-$kind.seconds"
      })"
      expect "$1: input held open, $kind: refused" refused "$(name_answer "$3" "$out")"
      expect "$1: input held open, $kind: in time" yes \
        "$([ "$(cat "$TMP/$2-$kind.seconds")" -le 10 ] && echo yes || cat "$TMP/$2-$kind.seconds")"
    ) &
  done
  wait
}

checks() { # <number> <label> <adapter> <argv…>
  local id="$1" label="$2" adapter="$3" state option old_exit=0 hook_env="" files
  local refusal="{\"refused\":\"$adapter\"}" quiet=""
  shift 3
  local hook_argv=("$@")
  [ "$adapter" != codex ] || old_exit=2
  # What Hermes hears when there is nothing to refuse.
  [ "$adapter" != hermes ] || quiet="{}"
  [ "$label" != "copilot, terminal" ] || quiet="{}"

  hung "$label" "hung-$id" "$adapter" >"$TMP/hung-$id.out" 2>&1 &
  for state in whole missing empty cut; do
    expect "$label, guard-hook.sh $state: refuses" "$refusal|0" "$(fire "$state" current "$(shell_call rm-everything)")"
    expect "$label, guard-hook.sh $state: allows" "$quiet|0" "$(fire "$state" current "$(shell_call ls)")"
    expect "$label, guard-hook.sh $state: an old atrium" "$quiet|$old_exit" "$(fire "$state" old "$(shell_call rm-everything)")"
  done

  # bash takes options from the environment.
  for option in SHELLOPTS=errexit SHELLOPTS=errexit:nounset POSIXLY_CORRECT=1; do
    hook_env="$option"
    hung "$label, $option" "hung-$id-$option" "$adapter" >"$TMP/hung-$id-$option.out" 2>&1 &
    for state in whole missing cut; do
      expect "$label, $option, guard-hook.sh $state: refuses" "$refusal|0" "$(fire "$state" current "$(shell_call rm-everything)")"
      expect "$label, $option, guard-hook.sh $state: allows" "$quiet|0" "$(fire "$state" current "$(shell_call ls)")"
    done
  done
  hook_env=""

  # Which calls may skip the guard: `never` would hold them for 4 seconds.
  local payload number=0
  for payload in "$READ" "$EDIT" "$SEARCH"; do
    number=$((number + 1))
    expect "$label: a call without a command goes ahead ($number)" "$quiet|0" "$(fire whole never "$payload")"
  done
  number=0
  for payload in "${CHECKED[@]}"; do
    number=$((number + 1))
    expect "$label: the guard sees payload $number" "$refusal|0" "$(fire whole current "$payload")"
  done
  # A full disk has no room for the file behind <<<.
  hook_argv=(bash -c 'trap "" XFSZ; ulimit -f 0; exec "$@"' full-disk "$@")
  expect "$label, full disk: refuses" "$refusal|0" "$(fire whole current "${CHECKED[0]}")"
  hung "$label, full disk" "hung-$id-disk" "$adapter" >"$TMP/hung-$id-disk.out" 2>&1 &
  hook_argv=("$@")

  # (In a terminal the hook scripts read their whole payload first.)
  case "$label" in *", terminal") ;; *) held "$label" "held-$id" "$adapter" >"$TMP/hung-$id-held.out" 2>&1 & ;; esac

  # Without guard-hook.sh the hook scripts have a deadline of their own.
  if [ "$id" -gt 6 ]; then
    hung_state=missing hung "$label, guard-hook.sh missing" "hung-$id-missing" "$adapter" >"$TMP/hung-$id-missing.out" 2>&1 &
  fi

  # A parent can have its children ignore TERM, for good.
  hook_argv=(bash -c 'trap "" TERM; exec "$@"' ignore-term "$@")
  hung "$label, TERM ignored" "hung-$id-term" "$adapter" >"$TMP/hung-$id-term.out" 2>&1 &

  # A sandbox without /dev/fd: the guard is asked without a deadline.
  if [ -n "$SANDBOX" ]; then
    hook_argv=(sandbox-exec -p "$SANDBOX" "$@")
    expect "$label, no /dev/fd: refuses" "$refusal|0" "$(fire whole current "$(shell_call rm-everything)")"
    expect "$label, no /dev/fd: allows" "$quiet|0" "$(fire whole current "$(shell_call ls)")"
  fi

  # Too few descriptors to wait for the guard: it is asked without a deadline.
  # (Linux shells need more than 10 to run any hook that redirects.)
  for files in 11 12 13 14; do
    hook_argv=(bash -c 'ulimit -n "$0" && exec "$@"' "$files" "$@")
    expect "$label, $files descriptors: refuses" "$refusal|0" "$(fire whole current "$(shell_call rm-everything)")"
    expect "$label, $files descriptors: allows" "$quiet|0" "$(fire whole current "$(shell_call ls)")"
  done
  wait
  cat "$TMP/hung-$id"*.out
}

claude="$(entry claude-code .claude/settings.json)"
codex="$(entry codex .codex/hooks.json)"
grok="$(entry grok .grok/hooks/atrium-grok.json)"
cursor="$(entry cursor-agent .cursor/hooks.json)"
expect "cursor-agent: the limit leaves room for the refusal" 15 "$(jq .timeout <<<"$cursor")"
install kimi
expect "kimi: the limit leaves room for the refusal" "timeout = 15" \
  "$(grep -A2 '^event = "PreToolUse"' "$TMP/home-kimi/.kimi-code/config.toml" | tail -1)"
install devin
expect "devin: the limit leaves room for the refusal" 15 \
  "$(jq '.hooks.PreToolUse[].hooks[].timeout' "$TMP/home-devin/.config/devin/config.json")"
install copilot
expect "copilot: the limit leaves room for the refusal" 15 \
  "$(jq '.hooks.preToolUse[].timeoutSec' "$TMP/home-copilot/.copilot/hooks/atrium.json")"
install goose
expect "goose: its own limit, 30 seconds, is left alone" null \
  "$(jq '.hooks.PreToolUse[].hooks[].timeout' "$TMP/home-goose/.agents/plugins/atrium-goose/hooks/hooks.json")"
expect "claude-code: the limit leaves room for the refusal" 15 "$(jq .timeout <<<"$claude")"
expect "codex: the limit leaves room for the refusal" 15 "$(jq .timeout <<<"$codex")"
expect "grok: the limit leaves room for the refusal" 15 "$(jq .timeout <<<"$grok")"

# Killed with the input read: never ask again on what is left of it. (On
# Windows the script is sourced, so whatever kills it kills the hook.)
for pair in "claude-code=$claude" "codex=$codex" "grok=$grok" "cursor-agent=$cursor"; do
  hook_argv=(sh -c "$(jq -r .command <<<"${pair#*=}")")
  expect "${pair%%=*}: a killed guard-hook.sh blocks" "|2" "$(fire killed current "$(shell_call rm-everything)")"
done

checks 1 "claude-code" claude-code sh -c "$(jq -r .command <<<"$claude")" >"$TMP/1" 2>&1 &
checks 2 "codex" codex sh -c "$(jq -r .command <<<"$codex")" >"$TMP/2" 2>&1 &
checks 3 "grok" grok sh -c "$(jq -r .command <<<"$grok")" >"$TMP/3" 2>&1 &
checks 4 "claude-code on Windows" claude-code bash "$ROOT/adapters/claude-code/atrium-runtime-hook.sh" guard >"$TMP/4" 2>&1 &
checks 5 "grok on Windows" grok bash "$ROOT/adapters/grok/atrium-runtime-hook.sh" guard >"$TMP/5" 2>&1 &
checks 6 "cursor-agent" cursor-agent sh -c "$(jq -r .command <<<"$cursor")" >"$TMP/6" 2>&1 &
wait
# The hook scripts. Devin's asks as goose: atrium has no refusal of its own for it.
script() { # <number> <label> <adapter> <script and arguments, in adapters/>
  local run="exec bash \"\$ATRIUM_DATA_DIR\"/adapters/$4" id="$1"
  checks "$id" "$2, chat" "$3" env ATRIUM_CHAT_SDK_HOOKS=1 sh -c "$run" >"$TMP/$id" 2>&1
  checks "$((id + 5))" "$2, terminal" "$3" sh -c "$run" >"$TMP/$((id + 5))" 2>&1
  local hook_argv=(sh -c "$run") started=$SECONDS out
  out="$(fire whole slow-report "$(shell_call rm-everything)")"
  expect "$2, terminal: refuses" "{\"refused\":\"$3\"}|0" "$out" >>"$TMP/$id"
  expect "$2, terminal: reporting doesn't hold the refusal" yes \
    "$([ $((SECONDS - started)) -lt 10 ] && echo yes || echo "$((SECONDS - started)) s")" >>"$TMP/$id"
}
script 7 kimi kimi "kimi/kimi-hook.sh pre-tool-use pre-tool-use" &
script 8 devin goose "devin/devin-hook.sh pre-tool-use pre-tool-use" &
script 9 goose goose "goose/goose-hook.sh pre-tool-use pre-tool-use" &
script 10 hermes hermes "hermes/hermes-hook.sh pre_tool_call" &
script 11 copilot copilot "copilot/copilot-hook.sh preToolUse" &
wait
for number in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do cat "$TMP/$number"; done >"$TMP/all"
cat "$TMP/all"
expect "ask_guard is the same in all five hook scripts" "5 1" \
  "$(for name in kimi devin goose hermes copilot; do
    sed -n '/^ask_guard() {/,/^}/p' "$ROOT/adapters/$name/$name-hook.sh" | cksum
  done | sort | uniq -c | awk '{ total += $1; kinds++ } END { print total, kinds }')"
expect "the guard was never started for a call without a command" "" "$(cat "$TMP/never.log" 2>/dev/null || true)"

expect "every check ran" "$([ -n "$SANDBOX" ] && echo 1252 || echo 1220)" "$(grep -c '^\[' "$TMP/all" || true)"
[ ! -s "$TMP/failures" ] || {
  printf '%d failure(s)\n' "$(grep -c x "$TMP/failures")"
  exit 1
}
