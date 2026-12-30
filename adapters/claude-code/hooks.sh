#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage Claude Code hook installation for atrium.
# Subcommands: install, uninstall, status
# Output: JSON to stdout, diagnostics to stderr

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status>}"
SETTINGS_FILE="${HOME}/.claude/settings.json"
# atrium's synchronous prompt hooks, which the launch commands pass to the
# terminal Claude they start with `--settings` (see build_prompt_hooks_file).
PROMPT_HOOKS_FILE="${HOME}/.claude/atrium-prompt-hooks.json"
# Shared with statusline.sh: both rewrite settings.json, from every instance.
SETTINGS_LOCK="${HOME}/.claude/.atrium-settings.lock"
# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
# and `..` through it resolves physically, so find shared/ from the logical path.
ADAPTER_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$ADAPTER_DIR" in
  */.managed/*/generations/*) SHARED_DIR="${ADAPTER_DIR%/.managed/*}/shared" ;;
  *) SHARED_DIR="${ADAPTER_DIR%/*}/shared" ;;
esac
source "$SHARED_DIR/config-file.sh"
source "$SHARED_DIR/windows-hook-command.sh"

if ! command -v jq &>/dev/null; then
  echo '{"error": "jq is required for hook management"}' >&2
  exit 1
fi

# Marker embedded as the first statement of every atrium-owned hook command.
# The regex below is used by install/uninstall/status to identify hooks we own,
# including legacy command shapes from prior releases. Add legacy alternates
# when bumping the command format; prune once old releases age out.
ATRIUM_HOOK_MARKER_PREFIX="ATRIUM_HOOK_MARKER=atrium-runtime-hook"
# claude-hook-entry.sh is the post-1.19.2 emit path (Cursor dual-fire guard).
# Legacy inline `hook emit` / inject-context tokens stay so uninstall still
# strips pre-bump installs. `atrium-runtime-hook` also matches the Windows
# commands, which run atrium-runtime-hook.sh.
ATRIUM_HOOK_MARKER_RE='atrium-runtime-hook|claude-hook-entry\.sh|atrium hook emit|skills resolve-manifest|skills resolve-prompt-sigils|atrium/hook-port|/resolve|pane-name-check\.sh|inject-context\.sh'

# Grok runs this file's hooks too, through its Claude compatibility, and on
# Windows it runs them through PowerShell, which cannot parse the POSIX
# commands below. There every hook becomes a plain `<bash.exe>
# atrium-runtime-hook.sh <mode> …` command instead; see
# ../shared/windows-hook-command.sh. Empty off Windows, or when no plain path
# exists, which keeps the POSIX commands.
WINDOWS_HOOK=""
if atrium_hooks_on_windows; then
  WINDOWS_HOOK="$(atrium_windows_hook_launcher claude-code "$HOME/.claude")" \
    || echo "atrium hooks: no space-free path to bash.exe or the atrium data dir; Claude Code hooks keep POSIX commands, which Grok cannot run on Windows" >&2
fi

# Cursor Agent also executes ~/.claude/settings.json hooks. Prefix every
# non-entry atrium command with this so those hijacked invocations no-op
# before they can emit as claude-code, inject Claude context, or nudge
# rename under a Cursor pane. Real Claude Code never sets the var.
CURSOR_GUARD='[ -z "${CURSOR_INVOKED_AS:-}" ] || exit 0'

# Chat sidecar (ATRIUM_CHAT_SDK_HOOKS=1) owns atrium dispatch via SDK hooks.
# Prefix non-entry commands so shell dual-fire is suppressed when user
# settings still load for chat. claude-hook-entry.sh has its own early-exit.
CHAT_SDK_GUARD='[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || exit 0'
GROK_GUARD='[ -z "${GROK_HOOK_EVENT:-}" ] || exit 0'

# settings.json is global, so these hooks also fire for Claude Code sessions
# started outside atrium. Bail in the hook's own shell there instead of
# spawning a script per event just to have it exit (~150 ms each on Windows).
ATRIUM_GUARD='[ -n "${ATRIUM:-}" ] || exit 0'

# Claude Code skips its native quick reply (an answer to a message sent while
# it works) whenever any synchronous UserPromptSubmit hook is registered, and
# settings.json is loaded by atrium's chat panes too. So settings.json holds
# atrium's prompt hooks as async copies, and the synchronous originals go to
# PROMPT_HOOKS_FILE, which atrium's terminal launch passes with `--settings`
# along with ATRIUM_CLAUDE_PROMPT_HOOKS=1; that variable stops the async copies
# there. Chat panes run the prompt steps themselves before each send, and a
# `claude` typed by hand into an atrium terminal gets the async copies: its
# prompt context arrives a step late instead of not at all.
PROMPT_COPY_GUARD='[ -z "${ATRIUM_CLAUDE_PROMPT_HOOKS:-}" ] || exit 0'

# Event table: kebab-case event name, Claude settings key, matcher.
# Each event becomes one hook entry in the corresponding settings.json key.
#
# `TaskCreated` / `TaskCompleted` are intentionally omitted: Claude Code
# fires those on its INTERNAL todo-tracker (`TaskCreate`/`TaskUpdate`
# tool ticks), not on atrium task-card lifecycle. Subscribing here
# generated spurious "moved to review" PTY instructions every time the
# agent ticked off a sub-todo. Atrium's canonical signal for card
# transition is the explicit `atrium task set-in-review` / `set-done`
# CLI commands.
EVENTS=$'session-start\tSessionStart\tstartup|resume
session-end\tSessionEnd\t*
pre-tool-use\tPreToolUse\t.*
post-tool-use\tPostToolUse\t.*
stop\tStop\t.*
notification\tNotification\t.*
user-prompt-submit\tUserPromptSubmit\t.*
permission-request\tPermissionRequest\t.*
subagent-start\tSubagentStart\t.*
subagent-stop\tSubagentStop\t.*
stop-failure\tStopFailure\t.*
pre-compact\tPreCompact\t.*
post-compact\tPostCompact\t.*'

# The SessionStart sources that get atrium's context (the manifest sections and
# the inject-context hop). Compaction and /clear drop it from the window, so it
# goes back in; Claude Code fires SessionStart with source "compact" after a
# compaction, SDK chat panes included (verified 2026-10-29, Agent SDK 0.3.283 +
# Claude Code 2.1.312). The lifecycle session-start emit stays startup|resume.
CONTEXT_SESSION_MATCHER="startup|resume|compact|clear"

# Build the hook command string for a given event. Resolved at hook-fire
# time against the pane's injected env vars so stable/dev/beta can
# coexist. All lifecycle emit goes through claude-hook-entry.sh, which:
#   - refuses Cursor Agent dual-fires (CURSOR_INVOKED_AS + payload shape)
#   - normalizes post-tool-use / stop payloads
#   - trails with exit 0 so any CLI failure never breaks the session
# Path uses ${ATRIUM_DATA_DIR:-...} so the same settings.json entry hits
# whichever atrium channel launched the pane (PTY injects ATRIUM_DATA_DIR).
build_hook_command() {
  local event="$1"
  local entry
  if [ -n "$WINDOWS_HOOK" ]; then
    printf '%s entry %s' "$WINDOWS_HOOK" "$event"
    return
  fi
  entry="\"\${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/claude-code/claude-hook-entry.sh\" $event"
  printf '%s; %s; %s; exit 0' "$ATRIUM_HOOK_MARKER_PREFIX" "$ATRIUM_GUARD" "$entry"
}

# Assemble the full hooks object by walking the event table, then append the
# claude-specific context-inject entry whose stdout is consumed as session
# context. Emits JSON shaped like { "SessionStart": [...], ... }.
build_all_hooks() {
  local hooks='{}'
  local event key matcher cmd entry
  while IFS=$'\t' read -r event key matcher; do
    [ -n "${event:-}" ] || continue
    cmd="$(build_hook_command "$event")"
    entry="$(jq -n --arg matcher "$matcher" --arg cmd "$cmd" \
      '[{matcher: $matcher, hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
    hooks="$(jq --arg key "$key" --argjson entry "$entry" \
      '.[$key] = (.[$key] // []) + $entry' <<< "$hooks")"
  done <<< "$EVENTS"

  # Claude-specific: SessionStart context whose stdout becomes session
  # context. Calls `atrium skills resolve-manifest` at hook-fire time so the
  # injected context is the pane-specific v1 manifest emitted by
  # SkillsHandler::manifest() (per-adapter envelope normalization lives there
  # per NFR18). The CLI writes raw bytes shaped for the target harness
  # directly to stdout — no jq, no per-harness wrap here.
  #
  # Split into dedicated SessionStart entries (--section context|agent|
  # director-rules|director-asks|skills) instead of one: Claude Code collapses a hook's output
  # past ~10K into a short preview, so a hook per section gives each section its
  # own 10K budget (max headroom). director-rules is atrium's rules for an HQ
  # director or delegated staff, apart from the owner's instructions in agent;
  # it prints nothing for anyone else, and an older CLI that doesn't know the
  # section fails quietly (`|| true`) while its daemon still puts the rules in
  # agent. director-asks is part 2 of a director's rules (asking the owner,
  # briefing work and accepting it): empty for anyone else, and a daemon that
  # doesn't know it keeps those rules in director-rules. projects is a director's project cards (a worker's, when it was
  # given related projects): empty for anyone else, and an older daemon puts
  # them in context instead.
  #
  # NO CHAT_SDK_GUARD here: the SDK's SessionStart hook callback never fires for
  # claude-sdk chat panes (verified 2026-07-25 — no `hook emit session-start`,
  # no manifest, no inject hop reaches the daemon), so guarding these would
  # leave chat panes with no atrium-context at all. The shell hook is the sole
  # working SessionStart context source there; every other event keeps the
  # guard because its SDK callback does fire.
  #
  # The director-rules hook vouches that the director-asks one is installed
  # beside it (ATRIUM_DIRECTOR_ASKS_HOOK, `with-asks` on Windows). Without its
  # word, as in a session still running older hooks, atrium has part 1 point to
  # part 2. An older CLI ignores the variable; it would refuse a flag. When the
  # request for either part fails, its hook prints atrium's own pointer to it.
  #
  # 20 seconds, since the CLI itself gives up after 10, and starting it can take
  # several more on a busy computer: a late answer still arrives, and a failed
  # one leaves time for the pointer.
  local ctx_section ctx_cmd ctx_entry ctx_env ctx_word ctx_else
  for ctx_section in context agent director-rules director-asks skills projects; do
    ctx_env="" ctx_word="" ctx_else=true
    if [ "$ctx_section" = director-rules ]; then
      ctx_env="ATRIUM_DIRECTOR_ASKS_HOOK=1 " ctx_word=" with-asks"
    fi
    case "$ctx_section" in director-*)
      ctx_else='{ s=$?; [ -z "${ATRIUM:-}" ] || bash "${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/shared/director-rules-pointer.sh" claude-code '"$ctx_section"' $s; } 2>/dev/null || true'
    esac
    if [ -n "$WINDOWS_HOOK" ]; then
      ctx_cmd="$WINDOWS_HOOK manifest $ctx_section$ctx_word"
    else
      ctx_cmd="$(printf '%s; %s; [ -n "${ATRIUM:-}" ] && %s"${ATRIUM_CLI_PATH:-atrium}" skills resolve-manifest --pane-id "${ATRIUM_PANE_ID:-}" --adapter claude-code --section %s 2>/dev/null || %s' \
        "$ATRIUM_HOOK_MARKER_PREFIX" "$CURSOR_GUARD" "$ctx_env" "$ctx_section" "$ctx_else")"
    fi
    ctx_entry="$(jq -n --arg cmd "$ctx_cmd" --arg matcher "$CONTEXT_SESSION_MATCHER" \
      '[{matcher: $matcher, hooks: [{type: "command", command: $cmd, timeout: 20}]}]')"
    hooks="$(jq --argjson ctx "$ctx_entry" '.SessionStart += $ctx' <<< "$hooks")"
  done

  # An agent's notebook, in three hooks because Claude Code cuts each one's
  # output at 10,000 characters: atrium fills them in order, so a notebook that
  # fits in the first leaves the others empty. An older CLI refuses `--part`
  # with status 2: the first hook then asks the old way, and the others print
  # nothing. Any other failure prints nothing, or the first could repeat what
  # the others print. A resumed conversation still holds what its start got.
  local notebook_part notebook_cmd notebook_else notebook_entry
  for notebook_part in 1 2 3; do
    notebook_else=true
    [ "$notebook_part" != 1 ] \
      || notebook_else='{ [ $? != 2 ] || "${ATRIUM_CLI_PATH:-atrium}" memory notebook --context 2>/dev/null; } || true'
    if [ -n "$WINDOWS_HOOK" ]; then
      notebook_cmd="$WINDOWS_HOOK notebook $notebook_part"
    else
      notebook_cmd="$(printf '%s; %s; [ -n "${ATRIUM:-}" ] || exit 0; "${ATRIUM_CLI_PATH:-atrium}" memory notebook --context --part %s --of 3 2>/dev/null || %s' \
        "$ATRIUM_HOOK_MARKER_PREFIX" "$CURSOR_GUARD" "$notebook_part" "$notebook_else")"
    fi
    notebook_entry="$(jq -n --arg cmd "$notebook_cmd" --arg matcher "startup|compact|clear" \
      '[{matcher: $matcher, hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
    hooks="$(jq --argjson s "$notebook_entry" '.SessionStart += $s' <<< "$hooks")"
  done

  # `+name@scope` sigil auto-resolve: appended to UserPromptSubmit so the
  # CLI scans the prompt for sigils, resolves bodies via the registry,
  # and emits `{"hookSpecificOutput": {"additionalContext": <bodies>},
  # "systemMessage": "↻ loaded: ..."}` for Claude Code to inject as
  # this-turn context. Empty prompts and prompts without sigils emit
  # `{}\n` (no-op envelope). The `|| true` trailer guarantees the hook
  # never blocks prompt submission (NFR8-style fail-open).
  local sigil_cmd sigil_entry
  if [ -n "$WINDOWS_HOOK" ]; then
    sigil_cmd="$WINDOWS_HOOK sigils"
  else
    sigil_cmd="$(printf '%s; %s; %s; [ -n "${ATRIUM:-}" ] && "${ATRIUM_CLI_PATH:-atrium}" skills resolve-prompt-sigils --pane-id "${ATRIUM_PANE_ID:-}" --adapter claude-code 2>/dev/null || true' \
      "$ATRIUM_HOOK_MARKER_PREFIX" "$CURSOR_GUARD" "$CHAT_SDK_GUARD")"
  fi
  sigil_entry="$(jq -n --arg cmd "$sigil_cmd" \
    '[{matcher: ".*", hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson s "$sigil_entry" '.UserPromptSubmit += $s' <<< "$hooks")"

  # Epic 77 Story 77.5 / Epic 78 Story 78.3 — context-injection pipeline
  # delivery: atrium's RunCommandStatusProvider (and future post-action /
  # prompt-aware providers) run in the hook server's context_injection pipeline
  # and the assembled envelope rides the `atriumContext` field on the
  # /api/adapter/* HTTP response. `inject-context.sh <event>` POSTs the native
  # hook payload to that route, reads `atriumContext`, and renders Claude's
  # native envelope per event:
  #   - SessionStart      → run-command defined+running list (raw-text/identity,
  #     a SECOND SessionStart context source alongside resolve-manifest).
  #   - UserPromptSubmit  → the pipeline atriumContext, additive to the existing
  #     sigil UserPromptSubmit entry (hookSpecificOutput; `{}` no-op).
  #   - PreToolUse        → terse "already running" nudge before a shell-class
  #     tool call (hookSpecificOutput.additionalContext; `{}` no-op otherwise).
  #   - PostToolUse       → post-action context (the PostToolUse payload carries
  #     the tool RESULT; hookSpecificOutput; `{}` no-op otherwise).
  # claude-code is the VERIFIED injection baseline (every hookEnvelopes kind is
  # hookSpecificOutput); other adapters declare the events they can't consume as
  # `none` and wire no injection there (the grok-revert lesson: no dead wiring).
  # Resolved via ${ATRIUM_DATA_DIR:-...} so stable / dev / beta installs coexist.
  local inject_base inject_ss_base inject_ss inject_ups inject_pt inject_post
  inject_base="$CURSOR_GUARD; $CHAT_SDK_GUARD; $ATRIUM_GUARD; \${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/claude-code/inject-context.sh"
  # SessionStart carries no CHAT_SDK_GUARD, for the same reason as the
  # resolve-manifest entries above (dead SDK callback). Beyond the provider
  # content itself, this hop is what records the `sessionStart` injection-log
  # entry the chat UI anchors its session-context marker to — guarded, chat
  # panes get the context but no marker.
  inject_ss_base="$CURSOR_GUARD; $ATRIUM_GUARD; \${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/claude-code/inject-context.sh"
  if [ -n "$WINDOWS_HOOK" ]; then
    inject_base="$WINDOWS_HOOK inject"
    inject_ss_base="$inject_base"
  fi
  inject_ss="$(jq -n --arg cmd "$inject_ss_base session-start" --arg matcher "$CONTEXT_SESSION_MATCHER" \
    '[{matcher: $matcher, hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson e "$inject_ss" '.SessionStart += $e' <<< "$hooks")"
  inject_ups="$(jq -n --arg cmd "$inject_base user-prompt-submit" \
    '[{matcher: ".*", hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson e "$inject_ups" '.UserPromptSubmit += $e' <<< "$hooks")"
  inject_pt="$(jq -n --arg cmd "$inject_base pre-tool-use" \
    '[{matcher: ".*", hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson e "$inject_pt" '.PreToolUse += $e' <<< "$hooks")"
  inject_post="$(jq -n --arg cmd "$inject_base post-tool-use" \
    '[{matcher: ".*", hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson e "$inject_post" '.PostToolUse += $e' <<< "$hooks")"

  # Catastrophic-command guard. `atrium guard check` refuses only a command
  # that could erase /, the home folder, system folders or a disk, and prints
  # a PreToolUse deny whose reason Claude reads; otherwise it prints nothing.
  # It refuses only through that JSON and the command always exits 0: an atrium
  # CLI from before `guard` writes its usage error to stderr, which is dropped,
  # so an old CLI can never block a command. No CHAT_SDK_GUARD: chat panes load
  # these user settings and have no other guard. Grok and Cursor run this file
  # too and have their own guard entries.
  #
  # Claude Code runs the call when a hook overruns its limit, so guard-hook.sh
  # refuses after 4 seconds without an answer, and the limit leaves it room
  # (ATR-6680). When that file is missing or damaged, the guard is called
  # directly; when it was killed, maybe with the input read, the call is
  # refused. `onFailure: "block"` would also refuse on a timeout, but it stops
  # every call when the hook itself is gone, so it stays out.
  local guard_cmd guard_entry
  if [ -n "$WINDOWS_HOOK" ]; then
    guard_cmd="$WINDOWS_HOOK guard"
  else
    guard_cmd="$(printf '%s; %s; %s; [ -n "${ATRIUM:-}" ] || exit 0; rc=0; bash "${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/shared/guard-hook.sh" claude-code 2>/dev/null || rc=$?; [ $rc -le 128 ] || { echo "The atrium safety check was stopped before it answered, so this did not run. Try again." >&2; exit 2; }; [ $rc = 10 ] || "${ATRIUM_CLI_PATH:-atrium}" guard check --adapter claude-code 2>/dev/null || true' \
      "$ATRIUM_HOOK_MARKER_PREFIX" "$CURSOR_GUARD" "$GROK_GUARD")"
  fi
  # Every tool: the guard reads any payload whose input carries a command (an
  # MCP shell server, a renamed shell tool), not a fixed list of tool names,
  # and prints nothing for the rest.
  guard_entry="$(jq -n --arg cmd "$guard_cmd" \
    '[{matcher: ".*", hooks: [{type: "command", command: $cmd, timeout: 15}]}]')"
  hooks="$(jq --argjson g "$guard_entry" '.PreToolUse += $g' <<< "$hooks")"

  printf '%s' "$hooks"
}

# The settings.json form of build_all_hooks: its UserPromptSubmit entries as
# async copies that stand down under ATRIUM_CLAUDE_PROMPT_HOOKS. A Windows
# command is a plain `<bash.exe> …/atrium-runtime-hook.sh <mode>` with no shell
# to run a guard in, so there the copy names the `background` mode instead.
settings_hooks() {
  jq --arg guard "$PROMPT_COPY_GUARD" --arg windows "$WINDOWS_HOOK" '
    .UserPromptSubmit |= map(.hooks |= map(
      .async = true
      | .command = (if $windows == ""
          then $guard + "; " + .command
          else (.command | sub("atrium-runtime-hook\\.sh "; "atrium-runtime-hook.sh background "))
          end)
    ))
  ' <<< "$1"
}

# PROMPT_HOOKS_FILE's contents: build_all_hooks' synchronous UserPromptSubmit
# entries as a settings document for `claude --settings`.
prompt_hooks_document() {
  jq '{hooks: {UserPromptSubmit: .UserPromptSubmit}}' <<< "$1"
}

ensure_settings_file() {
  local dir
  dir="$(dirname "$SETTINGS_FILE")"
  [ -d "$dir" ] || mkdir -p "$dir"
  [ -f "$SETTINGS_FILE" ] || echo '{}' > "$SETTINGS_FILE"
}

uninstall_mcp_server() {
  if command -v claude &>/dev/null; then
    claude mcp remove -s user atrium 2>/dev/null || true
  fi
}

# Check whether any hook under the listed settings keys matches the atrium
# marker. Args: one or more settings.json key names (e.g. SessionStart).
has_atrium_hooks_in() {
  local keys_json
  keys_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  jq -r \
    --argjson keys "$keys_json" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '[$keys[] as $k | (.hooks[$k] // [])[] | .hooks[]?.command] | any(test($marker))' \
    "$SETTINGS_FILE" 2>/dev/null || echo "false"
}

do_install() {
  local all_hooks new_hooks prompt_doc prompt_original=""
  [ -z "$WINDOWS_HOOK" ] || atrium_windows_write_hook_shim claude-code "$HOME/.claude"
  all_hooks="$(build_all_hooks)"
  new_hooks="$(settings_hooks "$all_hooks")"
  prompt_doc="$(prompt_hooks_document "$all_hooks")"

  atrium_config_lock "$SETTINGS_LOCK"
  ensure_settings_file

  # Before settings.json, so a launch never finds the async copies standing
  # down for a prompt hooks file that isn't there yet.
  [ ! -f "$PROMPT_HOOKS_FILE" ] || prompt_original="$(<"$PROMPT_HOOKS_FILE")"
  atrium_config_replace "$PROMPT_HOOKS_FILE" "$prompt_original" "$prompt_doc"

  # Deep-merge atrium hooks into existing settings.json. For every key in
  # new_hooks: strip any prior atrium entries, then append fresh ones.
  # Non-atrium hook entries are preserved untouched.
  local original updated
  original="$(<"$SETTINGS_FILE")"
  updated="$(jq \
    --argjson new_hooks "$new_hooks" \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    .hooks = (.hooks // {}) |
    reduce ($new_hooks | keys_unsorted[]) as $k (.;
      .hooks[$k] = (
        [(.hooks[$k] // [])[] | select(.hooks | all(.command | test($marker) | not))]
        + $new_hooks[$k]
      )
    )
    ' <<< "$original")"

  atrium_config_replace "$SETTINGS_FILE" "$original" "$updated"
  atrium_config_unlock

  uninstall_mcp_server

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  if [ ! -f "$SETTINGS_FILE" ]; then
    rm -f "${PROMPT_HOOKS_FILE:?}"
    echo '{"subcommand": "uninstall", "uninstalled": true}'
    return
  fi

  atrium_config_lock "$SETTINGS_LOCK"

  # Strip atrium entries from every category under .hooks, prune empty arrays,
  # drop .hooks entirely if nothing remains.
  local original updated
  original="$(<"$SETTINGS_FILE")"
  updated="$(jq \
    --arg marker "$ATRIUM_HOOK_MARKER_RE" \
    '
    if .hooks then
      .hooks |= with_entries(
        .value |= map(
          .hooks |= map(select(.command | test($marker) | not))
          | select(.hooks | length > 0)
        )
        | select(.value | length > 0)
      )
      | if (.hooks | length) == 0 then del(.hooks) else . end
    else . end
    ' <<< "$original")"

  atrium_config_replace "$SETTINGS_FILE" "$original" "$updated"
  rm -f "${PROMPT_HOOKS_FILE:?}"
  atrium_config_unlock

  uninstall_mcp_server

  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  if [ ! -f "$SETTINGS_FILE" ]; then
    echo '{"subcommand": "status", "installed": false, "activityHooks": false}'
    return
  fi

  # Session is considered installed only when both SessionStart and
  # SessionEnd are present — matches the prior contract.
  local start end session
  start="$(has_atrium_hooks_in SessionStart)"
  end="$(has_atrium_hooks_in SessionEnd)"
  if [ "$start" = "true" ] && [ "$end" = "true" ]; then
    session="true"
  else
    session="false"
  fi

  local activity
  activity="$(has_atrium_hooks_in PreToolUse PostToolUse Stop Notification UserPromptSubmit PermissionRequest SubagentStart SubagentStop StopFailure)"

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
