#!/usr/bin/env bash
# inject-context.sh — Antigravity (agy) PreInvocation context injector.
#
# Reads the PreInvocation payload on stdin and writes an agy `injectSteps`
# envelope to stdout carrying atrium's session context for this turn:
#   1. the SessionStart manifest (atrium-context.md + skills — tells the
#      agent it's running inside atrium and how to drive the CLI),
#   2. the SessionStart run-command pipeline `atriumContext` from the hook
#      server's context_injection pipeline (Epic 77 — RunCommandStatusProvider),
#   2b. the UserPromptSubmit pipeline `atriumContext` (Epic 78 Story 78.3 —
#      agy's PreInvocation hook IS its UserPromptSubmit-equivalent),
#   3. resolved `+name` sigil bodies for this turn's prompt,
#
# agy is injection-CAPABLE at SessionStart + UserPromptSubmit (both via this one
# PreInvocation hook, fired per user turn): it has no native SessionStart, so
# atrium maps SessionStart→PreInvocation gated on invocationNum==0. agy's
# PreToolUse (PreToolHookResult) and its post-tool path have no inject_steps
# field, so PreToolUse and PostToolUse are NOT injection points (postToolUse:
# none) — the run-command + prompt context ride this PreInvocation step.
#
# Confirmed agy envelope (verified 2026-06-04 via an isolated `agy --print`
# probe — the agent obeyed an injected directive):
#   {"injectSteps":[{"systemMessage":{"systemMessage":"<text>"}}, ...]}
# Each HookInjectedStep carries a HookSystemMessage whose `systemMessage`
# field is the text. agy's injected steps are per-invocation (ephemeral, not
# persisted to the conversation), so we re-inject every turn — which also
# means the context survives agy's context compaction.
#
# Gating: only the first invocation of a user turn (invocationNum==0) injects;
# continuation invocations (tool-loop steps) emit "{}" so the manifest isn't
# re-injected mid-turn (agy-hook-entry.sh doesn't start this for them). Fail-open everywhere: any error emits "{}" so a slow
# or unreachable atrium CLI never breaks agy's turn.
#
# ATRIUM_CLI_PATH / ATRIUM_DATA_DIR are passed in by the PreInvocation hook
# command (baked channel fallback at install time) because agy sanitizes the
# hook environment; ATRIUM_PANE_ID survives and is required.

set -u

emit_noop() {
  printf '{}\n'
  exit 0
}

# Chat sidecar owns injection; emit agy's JSON no-op envelope.
[ -z "${ATRIUM_CHAT_SDK_HOOKS:-}" ] || emit_noop

[ -n "${ATRIUM_PANE_ID:-}" ] || emit_noop
command -v jq >/dev/null 2>&1 || emit_noop
SCRIPT_DIR="${BASH_SOURCE[0]//\\//}"
SCRIPT_DIR="${SCRIPT_DIR%/*}"
[ -d "$SCRIPT_DIR" ] || SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=normalize-hook-payload.sh
. "$SCRIPT_DIR/normalize-hook-payload.sh" || emit_noop

# Sigils need this turn's prompt, which the user-prompt-submit shape carries.
agy_read_payload
agy_normalize user-prompt-submit
[ "$agy_inv" = "0" ] || emit_noop

CLI="${ATRIUM_CLI_PATH:-$HOME/.atrium/bin/atrium}"
DATA="${ATRIUM_DATA_DIR:-$HOME/.atrium}"

# Between the parts handed to the last jq; never in JSON or in a manifest.
SEP=$'\036'

# 1. Manifest (atrium-context.md + skills) — identity envelope → raw text.
manifest="$(exec "$CLI" skills resolve-manifest --pane-id "$ATRIUM_PANE_ID" --adapter antigravity 2>/dev/null)"

# 2. The hook server's context_injection pipeline (Epic 77/78), for
#    session-start and then user-prompt-submit: agy has one hook for both, and
#    the providers answer each differently. Both go in one curl; a request that
#    fails leaves an empty part.
contexts=""
port=""
[ ! -f "$DATA/hook-port" ] || IFS= read -r port <"$DATA/hook-port" || true
if [ -n "$port" ] && command -v curl >/dev/null 2>&1; then
  request=(-fsS --max-time 2 --connect-timeout 1 -X POST -w "$SEP"
    -H "Content-Type: application/json"
    -H "X-Atrium-Pane-Id: ${ATRIUM_PANE_ID}"
    --data-binary "$payload")
  route="http://127.0.0.1:${port}/api/adapter/antigravity"
  contexts="$(exec curl "${request[@]}" "$route/session-start" \
    --next "${request[@]}" "$route/user-prompt-submit" 2>/dev/null)"
fi

# 3. Sigils — `+name` bodies for this turn's prompt.
sigils="$(exec "$CLI" skills resolve-prompt-sigils --pane-id "$ATRIUM_PANE_ID" --adapter antigravity \
  2>/dev/null <<<"$normalized")"

# Each part that has text becomes its own injectSteps systemMessage.
jq -Rsc --arg sep "$SEP" '
  def chomp: if endswith("\n") then .[:-1] | chomp else . end;
  split($sep)
  | [ .[0],
      (.[1:-1][] | fromjson? | objects | .atriumContext // empty),
      (.[-1] | fromjson? | objects | .hookSpecificOutput | objects | .additionalContext // empty) ]
  | map(select(type == "string") | chomp | select(test("\\S")) | {systemMessage: {systemMessage: .}})
  | if . == [] then {} else {injectSteps: .} end
' 2>/dev/null <<<"$manifest$SEP$contexts$SEP$sigils" || emit_noop
