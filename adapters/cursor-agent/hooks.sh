#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage Cursor Agent hook installation for atrium.
# Cursor reads hooks from ~/.cursor/hooks.json with this shape:
#   { "version": 1, "hooks": { "sessionStart": [ { "type": "command", "command": "...", "timeout": 5 } ] } }
# Event names are camelCase (sessionStart, preToolUse, ...). See
# https://cursor.com/docs/hooks for the full reference.
# Subcommands: install, uninstall, status
# Output: JSON to stdout, diagnostics to stderr

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status>}"
HOOKS_FILE="${HOME}/.cursor/hooks.json"

if ! command -v jq &>/dev/null; then
  echo '{"error": "jq is required for hook management"}' >&2
  exit 1
fi

# Path to the companion entry script, expanded at hook-fire time via
# ${ATRIUM_DATA_DIR:-...} so the same hooks.json entry resolves to whichever
# atrium channel (stable / dev / beta) launched the pane. Cursor's
# shellExecutor still sees a `<binary> <args...>` shape — variable expansion
# is fine, only multi-statement inline pipelines get dropped (see
# cursor-hook-entry.sh for the why).
ENTRY_SCRIPT="\${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/cursor-agent/cursor-hook-entry.sh"

# Regex used by install/uninstall/status to identify hooks we own. Matches
# the entry-script filenames (cursor-hook-entry.sh for the activity flow,
# pane-name-check.sh for the per-prompt nudge) plus the pre-entry-script
# marker tokens so old installs still round-trip cleanly. The
# context-entry.sh token is retained as a legacy-only fallback so
# uninstall can still recognize hooks written by pre-59.7 releases that
# routed sessionStart context-injection through shared/context-entry.sh.
# Current installs never emit that path; the token is harmless because no
# new hook command matches it. Remove in a future cleanup release once
# pre-59.7 installs have aged out.
ATRIUM_HOOK_MARKER_RE='cursor-hook-entry\.sh|context-entry\.sh|inject-context\.sh|pane-name-check\.sh|atrium-runtime-hook|atrium hook emit|skills resolve-manifest|atrium/hook-port|/resolve'

# Event table: the atrium kebab-case event name we emit (passed to the
# entry script as argv[1]), the Cursor camelCase event name we register
# the hook under, and the matcher. Cursor treats matcher as an optional
# regex; "*" and "" are special cases.
#
# New CLI builds expose generation counters on response and stop hooks.
# Both share generation_id, so the usage ledger deduplicates delivery.
EVENTS=$'session-start\tsessionStart\t*
session-end\tsessionEnd\t*
user-prompt-submit\tbeforeSubmitPrompt\t*
pre-tool-use\tpreToolUse\t.*
post-tool-use\tpostToolUse\t.*
stop\tstop\t*
usage-update\tafterAgentResponse\t*
usage-update\tstop\t*
subagent-start\tsubagentStart\t.*
subagent-stop\tsubagentStop\t*'

# Build the hook command string for a given event. Shape:
#   /abs/path/to/cursor-hook-entry.sh <event>
# All payload normalization + atrium dispatch lives inside the entry script.
# See cursor-hook-entry.sh for the detailed why (Cursor's shellExecutor
# silently drops multi-statement inline pipelines; a plain binary + arg
# invocation is what reliably runs).
build_hook_command() {
  local event="$1"
  printf '%s %s' "$ENTRY_SCRIPT" "$event"
}

# Assemble the full hooks object by walking the event table, then append the
# cursor-specific sessionStart context-inject entry whose stdout is parsed by
# Cursor as JSON with `additional_context` (per cursor.com/docs/hooks).
build_all_hooks() {
  local hooks='{}'
  local event key matcher cmd entry
  while IFS=$'\t' read -r event key matcher; do
    [ -n "${event:-}" ] || continue
    cmd="$(build_hook_command "$event")"
    entry="$(jq -n --arg matcher "$matcher" --arg cmd "$cmd" \
      '[{type: "command", command: $cmd, matcher: $matcher, timeout: 5}]')"
    hooks="$(jq --arg key "$key" --argjson entry "$entry" \
      '.[$key] = (.[$key] // []) + $entry' <<< "$hooks")"
  done <<< "$EVENTS"

  # Second sessionStart entry: calls `atrium skills resolve-manifest`
  # which emits the Cursor additional_context envelope (per-adapter
  # normalized in SkillsHandler::manifest() per NFR18). The form is a
  # single binary-shaped invocation — Cursor's shellExecutor silently
  # drops multi-statement inline pipelines (per cursor-hook-entry.sh
  # docstring), so the command body must remain `<binary> <args...>`.
  # All variable expansion happens at hook-fire time. No `2>/dev/null
  # || true` suffix: the CLI itself returns exit 0 on the NFR8 fast-path
  # (Story 59.6 AC5), and Cursor's hook output parsing tolerates exit-0
  # + non-empty stdout cleanly.
  #
  # Split into THREE dedicated sessionStart entries (--section context|agent|
  # skills) instead of one: Claude Code caps hook output at 10K PER hook, so a
  # hook per section gives each section its own 10K budget (max headroom).
  # `--section %s` keeps the required single `<binary> <args...>` shape — no
  # inline pipeline, so Cursor's shellExecutor doesn't drop it.
  local ctx_section ctx_cmd ctx_entry
  for ctx_section in context agent skills; do
    ctx_cmd="\${ATRIUM_CLI_PATH:-\$HOME/.atrium/bin/atrium} skills resolve-manifest --pane-id \"\${ATRIUM_PANE_ID:-}\" --adapter cursor-agent --section $ctx_section"
    ctx_entry="$(jq -n --arg cmd "$ctx_cmd" \
      '[{type: "command", command: $cmd, matcher: "*", timeout: 5}]')"
    hooks="$(jq --argjson ctx "$ctx_entry" '.sessionStart += $ctx' <<< "$hooks")"
  done

  # Pane-name nudge: appended to beforeSubmitPrompt (Cursor's user-prompt
  # equivalent) so the agent gets a per-prompt reminder until the pane is
  # renamed off its default launcher name. Emits the same JSON envelope
  # used by the sessionStart context inject — additional_context.
  local rename_cmd rename_entry
  rename_cmd="\${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/shared/pane-name-check.sh cursor"
  rename_entry="$(jq -n --arg cmd "$rename_cmd" \
    '[{type: "command", command: $cmd, matcher: "*", timeout: 5}]')"
  hooks="$(jq --argjson r "$rename_entry" '.beforeSubmitPrompt += $r' <<< "$hooks")"

  # Epic 77 Story 77.5 — context-injection pipeline delivery: atrium's
  # RunCommandStatusProvider runs in the hook server's context_injection
  # pipeline and the assembled envelope rides the `atriumContext` field on the
  # /api/adapter/cursor-agent/session-start HTTP response. `inject-context.sh
  # session-start` POSTs the native hook payload to that route, reads
  # `atriumContext`, and renders Cursor's native sessionStart envelope
  # `{"additional_context": <ctx>}` (a SECOND sessionStart context source
  # alongside resolve-manifest). cursor-agent is injection-capable at
  # sessionStart ONLY — PreToolUse is incapable (adapter.json keeps
  # preToolUse: none; no dead wiring, per the grok-revert lesson). Single
  # binary-shaped invocation so Cursor's shellExecutor runs it cleanly;
  # ${ATRIUM_DATA_DIR:-...} expands at hook-fire time so stable / dev / beta
  # installs coexist.
  local inject_cmd inject_entry
  inject_cmd="\${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/cursor-agent/inject-context.sh session-start"
  inject_entry="$(jq -n --arg cmd "$inject_cmd" \
    '[{type: "command", command: $cmd, matcher: "*", timeout: 5}]')"
  hooks="$(jq --argjson e "$inject_entry" '.sessionStart += $e' <<< "$hooks")"

  # Catastrophic-command guard. `atrium guard check` refuses only a command
  # that could erase /, the home folder, system folders or a disk, and prints
  # Cursor's deny (`permission`, `user_message`, `agent_message`); otherwise
  # nothing. It refuses only through that JSON and the command always exits 0:
  # an atrium CLI from before `guard` writes its usage error to stderr, which
  # is dropped, so an old CLI can never block a command (Cursor reads exit 2
  # as a deny). No chat guard: the ACP engine runs these hooks in chat panes
  # too. The marker prefix makes the entry atrium-owned for reinstall/uninstall.
  #
  # Cursor runs the call when a hook overruns its limit, so guard-hook.sh
  # refuses after 4 seconds, well inside this hook's 15 (ATR-6692). When that
  # file is missing or damaged, the guard is called directly; when something
  # kills it, maybe with the payload read, the call is blocked.
  local guard_cmd guard_entry
  guard_cmd='ATRIUM_HOOK_MARKER=atrium-runtime-hook; [ -n "${ATRIUM_PANE_ID:-}" ] || exit 0; export ATRIUM_CLI_PATH="${ATRIUM_CLI_PATH:-$HOME/.atrium/bin/atrium}"; rc=0; bash "${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/shared/guard-hook.sh" cursor-agent 2>/dev/null || rc=$?; [ $rc -le 128 ] || { echo "The atrium safety check was stopped before it answered, so this did not run. Try again." >&2; exit 2; }; [ $rc = 10 ] || "$ATRIUM_CLI_PATH" guard check --adapter cursor-agent 2>/dev/null || true'
  guard_entry="$(jq -n --arg cmd "$guard_cmd" \
    '[{type: "command", command: $cmd, matcher: "Shell", timeout: 15}]')"
  hooks="$(jq --argjson g "$guard_entry" '.preToolUse += $g' <<< "$hooks")"

  printf '%s' "$hooks"
}

ensure_hooks_file() {
  local dir
  dir="$(dirname "$HOOKS_FILE")"
  [ -d "$dir" ] || mkdir -p "$dir"
  if [ ! -f "$HOOKS_FILE" ]; then
    echo '{"version": 1, "hooks": {}}' > "$HOOKS_FILE"
  fi
}

# Check whether any atrium-owned hook entries live under the listed event keys.
# Args: one or more event names (e.g. sessionStart).
has_atrium_hooks_in() {
  local keys_json
  keys_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  jq -r \
    --argjson keys "$keys_json" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '[$keys[] as $k | (.hooks[$k] // [])[] | .command // ""] | any(test($marker))' \
    "$HOOKS_FILE" 2>/dev/null || echo "false"
}

do_install() {
  ensure_hooks_file

  local new_hooks
  new_hooks="$(build_all_hooks)"

  # Deep-merge atrium hooks into hooks.json. Strip atrium-owned entries
  # from EVERY key (not just the new ones) so that retiring an event —
  # e.g. we used to wire Cursor's `stop` and now wire `afterAgentResponse`
  # instead — leaves no orphaned atrium entry under the old key. Non-
  # atrium entries in every key are preserved untouched. Then append
  # fresh atrium entries under the new keys. Force version=1: the only
  # schema version Cursor currently accepts.
  local updated
  updated="$(jq \
    --argjson new_hooks "$new_hooks" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    .version = 1 |
    .hooks = (.hooks // {}) |
    .hooks |= with_entries(
      .value |= map(select((.command // "") | test($marker) | not))
    ) |
    reduce ($new_hooks | keys_unsorted[]) as $k (.;
      .hooks[$k] = ((.hooks[$k] // []) + $new_hooks[$k])
    ) |
    .hooks |= with_entries(select(.value | length > 0))
    ' "$HOOKS_FILE")"

  local tmp="${HOOKS_FILE}.atrium-tmp"
  printf '%s\n' "$updated" > "$tmp"
  mv "$tmp" "$HOOKS_FILE"

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  if [ ! -f "$HOOKS_FILE" ]; then
    echo '{"subcommand": "uninstall", "uninstalled": true}'
    return
  fi

  # Strip atrium entries from every category under .hooks, prune empty arrays,
  # drop .hooks entirely if nothing remains.
  local updated
  updated="$(jq \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    if .hooks then
      .hooks |= with_entries(
        .value |= map(select((.command // "") | test($marker) | not))
        | select(.value | length > 0)
      )
      | if (.hooks | length) == 0 then .hooks = {} else . end
    else . end
    ' "$HOOKS_FILE")"

  local tmp="${HOOKS_FILE}.atrium-tmp"
  printf '%s\n' "$updated" > "$tmp"
  mv "$tmp" "$HOOKS_FILE"

  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  if [ ! -f "$HOOKS_FILE" ]; then
    echo '{"subcommand": "status", "installed": false, "activityHooks": false}'
    return
  fi

  # Session is considered installed only when both sessionStart and
  # sessionEnd carry atrium hooks — matches the contract of other adapters.
  local start end session
  start="$(has_atrium_hooks_in sessionStart)"
  end="$(has_atrium_hooks_in sessionEnd)"
  if [ "$start" = "true" ] && [ "$end" = "true" ]; then
    session="true"
  else
    session="false"
  fi

  local activity
  activity="$(has_atrium_hooks_in preToolUse postToolUse stop beforeSubmitPrompt subagentStart subagentStop)"

  echo "{\"subcommand\": \"status\", \"installed\": ${session}, \"activityHooks\": ${activity}}"
}

case "$SUBCOMMAND" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  status)    do_status ;;
  *)
    echo "{\"error\": \"Unknown subcommand: ${SUBCOMMAND}\"}" >&2
    exit 2
    ;;
esac
