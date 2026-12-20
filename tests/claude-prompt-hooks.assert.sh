#!/usr/bin/env bash
# Claude Code skips its native quick reply while any synchronous
# UserPromptSubmit hook is registered (CLI 2.1.353), so the install splits
# atrium's prompt hooks (ATR-5917):
#   - settings.json, which every Claude session reads (chat panes too), holds
#     background (`async`) copies that stand down in a terminal pane;
#   - ~/.claude/atrium-prompt-hooks.json holds the synchronous ones, and only
#     a terminal pane's launch passes it with --settings, marking itself with
#     ATRIUM_CLAUDE_PROMPT_HOOKS=1.
# Terminal panes keep the context before the prompt; chat panes register no
# synchronous prompt hook of atrium's.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADAPTER="$ROOT/adapters/claude-code"
TMP="$(mktemp -d /tmp/atrium-claude-prompt-hooks.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
FAILURES=0

pass() { printf '[PASS] %s\n' "$1"; }
fail() {
  printf '[FAIL] %s\n' "$1"
  FAILURES=$((FAILURES + 1))
}
expect() {
  if [ "$3" = "$2" ]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi
}

SETTINGS="$HOME/.claude/settings.json"
PROMPT_FILE="$HOME/.claude/atrium-prompt-hooks.json"
GUARD='[ -z "${ATRIUM_CLAUDE_PROMPT_HOOKS:-}" ] || exit 0; '

bash "$ADAPTER/hooks.sh" install >/dev/null

expect "settings.json prompt hooks all run in the background" "true" \
  "$(jq '[.hooks.UserPromptSubmit[].hooks[] | .async == true] | (length > 0 and all)' "$SETTINGS")"
expect "settings.json prompt hooks stand down in a terminal pane" "true" \
  "$(jq --arg guard "$GUARD" '[.hooks.UserPromptSubmit[].hooks[] | .command | startswith($guard)] | all' "$SETTINGS")"
expect "settings.json keeps the other events synchronous" "0" \
  "$(jq '[.hooks | to_entries[] | select(.key != "UserPromptSubmit") | .value[].hooks[] | select(.async == true)] | length' "$SETTINGS")"

expect "the prompt file holds only UserPromptSubmit" '["UserPromptSubmit"]' \
  "$(jq -c '.hooks | keys' "$PROMPT_FILE")"
expect "the prompt file's hooks are synchronous" "0" \
  "$(jq '[.hooks.UserPromptSubmit[].hooks[] | select(.async == true)] | length' "$PROMPT_FILE")"
expect "each settings copy is its prompt file hook behind the guard" "true" \
  "$(jq -n --arg guard "$GUARD" --slurpfile s "$SETTINGS" --slurpfile p "$PROMPT_FILE" '
    [$s[0].hooks.UserPromptSubmit[].hooks[].command] == [$p[0].hooks.UserPromptSubmit[].hooks[].command | $guard + .]')"

launch="$("$ADAPTER/build_launch_command.sh" '{"model":"sonnet"}')"
expect "a terminal launch marks itself and loads the prompt file" "true" \
  "$(jq --arg file "$PROMPT_FILE" '
    (.command | index("ATRIUM_CLAUDE_PROMPT_HOOKS=1")) as $env
    | (.command | index("claude")) as $claude
    | $env != null and $env < $claude
      and .command[$claude + 1] == "--settings" and .command[$claude + 2] == $file' <<<"$launch")"

own="$("$ADAPTER/build_launch_command.sh" '{"extraArgs":"--settings /x.json"}')"
expect "a launch with its own --settings is left alone" "true" \
  "$(jq --arg file "$PROMPT_FILE" '
    (.command | index("ATRIUM_CLAUDE_PROMPT_HOOKS=1")) == null
    and (.command | index($file)) == null
    and (.command | index("/x.json")) != null' <<<"$own")"

resume="$("$ADAPTER/build_resume_command.sh" session-1 '{}')"
expect "a terminal resume marks itself and loads the prompt file" "true" \
  "$(jq --arg file "$PROMPT_FILE" '
    (.command | index("ATRIUM_CLAUDE_PROMPT_HOOKS=1")) != null
    and (.command | index($file)) != null
    and .command[-2:] == ["--resume", "session-1"]' <<<"$resume")"

bash "$ADAPTER/hooks.sh" uninstall >/dev/null
if [ -e "$PROMPT_FILE" ]; then fail "uninstall removes the prompt file"; else pass "uninstall removes the prompt file"; fi

bare="$("$ADAPTER/build_launch_command.sh" '{}')"
expect "with no prompt file a launch adds nothing" "true" \
  "$(jq '(.command | index("ATRIUM_CLAUDE_PROMPT_HOOKS=1")) == null and (.command | index("--settings")) == null' <<<"$bare")"

if [ "$FAILURES" -ne 0 ]; then
  printf '%d failure(s)\n' "$FAILURES"
  exit 1
fi
