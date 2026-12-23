#!/usr/bin/env bash
set -euo pipefail

# hooks.sh — Manage Grok hook installation for atrium.
# Subcommands: install, uninstall, status
# Output: JSON to stdout, diagnostics to stderr
#
# Grok's hook discovery (per `xai_grok_hooks::discovery`) loads from:
#   1. ~/.grok/hooks/*.json           — user scope, always trusted
#   2. ~/.claude/settings.json        — Claude Code compatibility
#   3. <project>/.grok/hooks/*.json   — project scope, requires trust
#   4. <project>/.claude/settings.json — Claude Code compatibility
#
# Plugin-bundled hooks (`installed-plugins/<name>/hooks/hooks.json`)
# are NOT loaded by the hook dispatcher in v0 — they're indexed for
# `grok inspect` display but never fired. We therefore install at the
# user-scope path `~/.grok/hooks/atrium-grok.json` instead, where
# every event reliably dispatches.

SUBCOMMAND="${1:?Usage: hooks.sh <install|uninstall|status>}"
# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
# and `..` through it resolves physically, so find shared/ from the logical path.
ADAPTER_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$ADAPTER_DIR" in
  */.managed/*/generations/*) SHARED_DIR="${ADAPTER_DIR%/.managed/*}/shared" ;;
  *) SHARED_DIR="${ADAPTER_DIR%/*}/shared" ;;
esac
source "$SHARED_DIR/windows-hook-command.sh"

if ! command -v jq &>/dev/null; then
  echo '{"error": "jq is required for hook management"}' >&2
  exit 1
fi

HOOKS_DIR="${HOME}/.grok/hooks"
HOOKS_FILE="${HOOKS_DIR}/atrium-grok.json"

ATRIUM_HOOK_MARKER_PREFIX="ATRIUM_HOOK_MARKER=atrium-runtime-hook"
# `atrium-runtime-hook` also matches the Windows commands, which run
# atrium-runtime-hook.sh.
ATRIUM_HOOK_MARKER_RE='atrium-runtime-hook|atrium hook emit|skills resolve-manifest|skills resolve-prompt-sigils|atrium/hook-port|/resolve|pane-name-check\.sh'

# On Windows, Grok runs hooks through PowerShell unless told otherwise, and
# PowerShell cannot parse the POSIX commands below. There every hook becomes
# a plain `<bash.exe> atrium-runtime-hook.sh <mode> …` command instead; see
# ../shared/windows-hook-command.sh. Empty off Windows, or when no plain path
# exists, which keeps the POSIX commands.
WINDOWS_HOOK=""
if atrium_hooks_on_windows; then
  WINDOWS_HOOK="$(atrium_windows_hook_launcher grok "$HOME/.grok")" \
    || echo "atrium hooks: no space-free path to bash.exe or the atrium data dir; Grok hooks keep POSIX commands, which PowerShell cannot run" >&2
fi

# Chat-sidecar sessions receive injected context from the daemon AND their
# activity from the chat runtime's turn bridge — lifecycle `hook emit`
# commands are guarded too, else the engine's hook stream double-feeds the
# activity card and (with no engine stop hook) wedges it in "working".
CHAT_SDK_GUARD='[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || exit 0'
CHAT_SDK_JSON_NOOP='[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || printf "{}\n"'

# The hook file is global, so these also fire for Grok sessions with no atrium
# pane (started outside atrium). An emit there has nothing to attribute the
# event to; skip it and the normalizer + CLI spawns it costs.
PANE_GUARD='[ -n "${ATRIUM_PANE_ID:-}" ] || exit 0'

# Every atrium instance (stable, dev, each worktree) installs this one global
# file, so it names no instance: a pane's ${ATRIUM_CLI_PATH} picks its own CLI
# at hook-fire time, and every command needing the CLI runs only in a pane.
ATRIUM_CLI_FALLBACK="atrium"

# Adapter dir — where normalize-hook-payload.sh lives. Resolved at
# hook-fire time so the same hook entry works for stable/dev/beta.
NORMALIZER_REF='"${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/grok/normalize-hook-payload.sh"'

# Event table: atrium event name → grok hook event key → matcher.
#
# Matcher field MUST be omitted for grok v0 lifecycle hooks. Per the
# grok runtime, `xai_grok_hooks::config` warns and drops any entry on
# SessionStart / SessionEnd / UserPromptSubmit / Stop / Notification /
# SubagentStop that specifies a matcher (even an empty string). Only
# Pre/PostToolUse accept a matcher (matched against the tool name);
# we omit there too for consistency with the reference plugin shape
# (hookify, example-plugin).
EVENTS=$'session-start\tSessionStart\t
session-end\tSessionEnd\t
pre-tool-use\tPreToolUse\t
post-tool-use\tPostToolUse\t
post-tool-use-failure\tPostToolUseFailure\t
stop\tStop\t
stop-failure\tStopFailure\t
notification\tNotification\t
user-prompt-submit\tUserPromptSubmit\t
subagent-start\tSubagentStart\t
subagent-stop\tSubagentStop\t'

# Build the hook command string for a given event. EVERY event is
# piped through normalize-hook-payload.sh — grok emits camelCase
# (`sessionId`, `toolName`, `toolInput`, `prompt`, …) and atrium's
# activity-card reducer reads snake_case, so the remap is required
# for the card to render tool calls + prompts at all. Trails with
# `exit 0` so any CLI failure never blocks grok's tool/turn lifecycle.
#
# PostToolUseFailure has no atrium-side event of its own — normalize
# enriches it with `error` and we re-emit as `post-tool-use` so failed
# tools show on the activity card instead of vanishing.
build_hook_command() {
  local event="$1"
  local emit_event="$event"
  if [ "$event" = "post-tool-use-failure" ]; then
    emit_event="post-tool-use"
  fi
  if [ -n "$WINDOWS_HOOK" ]; then
    printf '%s emit %s %s' "$WINDOWS_HOOK" "$event" "$emit_event"
    return
  fi
  printf '%s; %s; %s; %s %s | "${ATRIUM_CLI_PATH:-%s}" hook emit %s --adapter grok --pane-id "${ATRIUM_PANE_ID:-}" --json 2>/dev/null; exit 0' \
    "$ATRIUM_HOOK_MARKER_PREFIX" "$CHAT_SDK_GUARD" "$PANE_GUARD" "$NORMALIZER_REF" "$event" "$ATRIUM_CLI_FALLBACK" "$emit_event"
}

# Build the plugin's hooks/hooks.json content.
build_hooks_json() {
  local hooks='{}'
  local event key matcher cmd entry
  while IFS=$'\t' read -r event key matcher; do
    [ -n "${event:-}" ] || continue
    cmd="$(build_hook_command "$event")"
    if [ -n "$matcher" ]; then
      entry="$(jq -n --arg matcher "$matcher" --arg cmd "$cmd" \
        '[{matcher: $matcher, hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
    else
      entry="$(jq -n --arg cmd "$cmd" \
        '[{hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
    fi
    hooks="$(jq --arg key "$key" --argjson entry "$entry" \
      '.[$key] = (.[$key] // []) + $entry' <<< "$hooks")"
  done <<< "$EVENTS"

  # SessionStart manifest. Split into a hook per section so each receives
  # Grok's per-hook output budget independently; director-rules prints nothing
  # for anyone atrium gives no rules, director-asks (part 2 of a director's
  # rules) nothing for anyone but a director, projects nothing for anyone with no
  # project cards.
  #
  # The director-rules hook vouches that the director-asks one is installed
  # beside it (ATRIUM_DIRECTOR_ASKS_HOOK, `with-asks` on Windows). Without its
  # word, as in a session still running older hooks, atrium has part 1 point to
  # part 2. An older CLI ignores the variable; it would refuse a flag. When the
  # request for either part fails, its hook prints atrium's own pointer to it.
  #
  # Those two get 12 seconds, since the CLI itself gives up after 10 and the
  # pointer comes after. The others keep 5: Grok runs these one after another,
  # so their limits add up.
  local ctx_section ctx_cmd ctx_entry ctx_env ctx_word ctx_else ctx_limit
  for ctx_section in context agent director-rules director-asks skills projects; do
    ctx_env="" ctx_word="" ctx_else=true ctx_limit=5
    if [ "$ctx_section" = director-rules ]; then
      ctx_env="ATRIUM_DIRECTOR_ASKS_HOOK=1 " ctx_word=" with-asks"
    fi
    case "$ctx_section" in director-*)
      ctx_limit=12
      ctx_else='{ s=$?; [ -z "${ATRIUM:-}" ] || bash "${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/shared/director-rules-pointer.sh" grok '"$ctx_section"' $s; } 2>/dev/null || true'
    esac
    if [ -n "$WINDOWS_HOOK" ]; then
      ctx_cmd="$WINDOWS_HOOK manifest $ctx_section$ctx_word"
    else
      ctx_cmd="$(printf '%s; %s; [ -n "${ATRIUM:-}" ] && %s"${ATRIUM_CLI_PATH:-atrium}" skills resolve-manifest --pane-id "${ATRIUM_PANE_ID:-}" --adapter grok --section %s 2>/dev/null || %s' \
        "$ATRIUM_HOOK_MARKER_PREFIX" "$CHAT_SDK_GUARD" "$ctx_env" "$ctx_section" "$ctx_else")"
    fi
    ctx_entry="$(jq -n --arg cmd "$ctx_cmd" --argjson limit "$ctx_limit" \
      '[{hooks: [{type: "command", command: $cmd, timeout: $limit}]}]')"
    hooks="$(jq --argjson ctx "$ctx_entry" '.SessionStart += $ctx' <<< "$hooks")"
  done

  # Prompt-time +name@scope sigil resolution emits the
  # hookSpecificOutput.additionalContext envelope Grok consumes.
  local sigil_cmd sigil_entry
  if [ -n "$WINDOWS_HOOK" ]; then
    sigil_cmd="$WINDOWS_HOOK sigils"
  else
    sigil_cmd="$(printf '%s; %s; %s; [ -n "${ATRIUM:-}" ] && "${ATRIUM_CLI_PATH:-atrium}" skills resolve-prompt-sigils --pane-id "${ATRIUM_PANE_ID:-}" --adapter grok 2>/dev/null || printf "{}\\n"' \
      "$ATRIUM_HOOK_MARKER_PREFIX" "$CHAT_SDK_JSON_NOOP" "$CHAT_SDK_GUARD")"
  fi
  sigil_entry="$(jq -n --arg cmd "$sigil_cmd" \
    '[{hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
  hooks="$(jq --argjson s "$sigil_entry" '.UserPromptSubmit += $s' <<< "$hooks")"

  # Dynamic providers run through atrium's hook server. The delivery script
  # extracts atriumContext and renders Grok's Claude-compatible envelope.
  local inject_base inject_event inject_key inject_cmd inject_entry
  inject_base="\${ATRIUM_DATA_DIR:-\$HOME/.atrium}/adapters/grok/inject-context.sh"
  [ -z "$WINDOWS_HOOK" ] || inject_base="$WINDOWS_HOOK inject"
  while IFS=$'\t' read -r inject_event inject_key; do
    inject_cmd="$inject_base $inject_event"
    inject_entry="$(jq -n --arg cmd "$inject_cmd" \
      '[{hooks: [{type: "command", command: $cmd, timeout: 5}]}]')"
    hooks="$(jq --arg key "$inject_key" --argjson entry "$inject_entry" \
      '.[$key] += $entry' <<< "$hooks")"
  done <<'EOF'
session-start	SessionStart
user-prompt-submit	UserPromptSubmit
pre-tool-use	PreToolUse
post-tool-use	PostToolUse
EOF

  # Catastrophic-command guard. `atrium guard check` refuses only a command
  # that could erase /, the home folder, system folders or a disk, and prints
  # a deny whose reason Grok shows the model; otherwise nothing. It refuses
  # only through that JSON and the command always exits 0: an atrium CLI from
  # before `guard` writes its usage error to stderr, which is dropped, so an
  # old CLI can never block a command (Grok reads exit 2 as a deny). `Bash` is
  # the Claude-style alias Grok maps to its shell tool. No CHAT_SDK_GUARD: the
  # ACP engine runs these hooks in chat panes too.
  #
  # Grok runs the call when a hook overruns its limit, so guard-hook.sh refuses
  # after 4 seconds without an answer, and the limit leaves it room (ATR-6680).
  # When that file is missing or damaged, the guard is called directly; when
  # it was killed, maybe with the input read, the call is refused.
  # `failClosed` would also refuse on a timeout, but it stops every command
  # when the hook itself is gone, so it stays out.
  local guard_cmd guard_entry
  if [ -n "$WINDOWS_HOOK" ]; then
    guard_cmd="$WINDOWS_HOOK guard"
  else
    guard_cmd="$(printf '%s; %s; rc=0; bash "${ATRIUM_DATA_DIR:-$HOME/.atrium}/adapters/shared/guard-hook.sh" grok 2>/dev/null || rc=$?; [ $rc -le 128 ] || { echo "The atrium safety check was stopped before it answered, so this did not run. Try again." >&2; exit 2; }; [ $rc = 10 ] || "${ATRIUM_CLI_PATH:-%s}" guard check --adapter grok 2>/dev/null || true' \
      "$ATRIUM_HOOK_MARKER_PREFIX" "$PANE_GUARD" "$ATRIUM_CLI_FALLBACK")"
  fi
  guard_entry="$(jq -n --arg cmd "$guard_cmd" \
    '[{matcher: "Bash", hooks: [{type: "command", command: $cmd, timeout: 15}]}]')"
  hooks="$(jq --argjson g "$guard_entry" '.PreToolUse += $g' <<< "$hooks")"

  # Keep the launch-time --rules wrapper as a compatibility fallback for
  # released Grok builds that predate additionalContext support. Patched/new
  # builds gain live context; older builds retain their static atrium rules.
  jq -n --argjson hooks "$hooks" \
    '{description: "atrium-grok hook bridge", hooks: $hooks}'
}

do_install() {
  mkdir -p "$HOOKS_DIR"
  [ -z "$WINDOWS_HOOK" ] || atrium_windows_write_hook_shim grok "$HOME/.grok"
  build_hooks_json > "$HOOKS_FILE.atrium-tmp"
  mv "$HOOKS_FILE.atrium-tmp" "$HOOKS_FILE"

  # Sweep up the legacy plugin install (atrium 0.1.0 shipped the plugin
  # variant before we discovered grok's plugin hooks aren't dispatched).
  local legacy="${HOME}/.grok/installed-plugins/atrium-grok-atrium"
  local registry="${HOME}/.grok/installed-plugins/registry.json"
  if [ -d "$legacy" ]; then
    rm -rf "$legacy"
  fi
  if [ -f "$registry" ]; then
    local updated tmp
    updated="$(jq 'del(.repos["atrium-grok-atrium"])' "$registry" 2>/dev/null || cat "$registry")"
    tmp="${registry}.atrium-tmp"
    printf '%s\n' "$updated" > "$tmp"
    mv "$tmp" "$registry"
  fi
  # Drop the stale config.toml `enabled` entry that referenced the legacy plugin.
  if [ -f "${HOME}/.grok/config.toml" ]; then
    sed -i '' '/"atrium-grok",/d; /"atrium-probe",/d' "${HOME}/.grok/config.toml" 2>/dev/null || true
  fi

  echo '{"subcommand": "install", "installed": true}'
}

do_uninstall() {
  if [ -f "$HOOKS_FILE" ]; then
    rm -f "$HOOKS_FILE"
  fi

  echo '{"subcommand": "uninstall", "uninstalled": true}'
}

do_status() {
  local installed=false
  local activity=false

  if [ -f "$HOOKS_FILE" ]; then
    installed=true
    if jq -e \
      --arg marker "$ATRIUM_HOOK_MARKER_RE" \
      '[.hooks.PreToolUse[0].hooks[]?.command, .hooks.PostToolUse[0].hooks[]?.command, .hooks.Stop[0].hooks[]?.command, .hooks.UserPromptSubmit[0].hooks[]?.command]
       | map(select(. != null))
       | any(test($marker))' "$HOOKS_FILE" >/dev/null 2>&1; then
      activity=true
    fi
  fi

  echo "{\"subcommand\": \"status\", \"installed\": ${installed}, \"activityHooks\": ${activity}}"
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
