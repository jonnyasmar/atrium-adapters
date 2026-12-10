#!/usr/bin/env bash
set -euo pipefail

# build_resume_command.sh — Build the command to resume an OpenCode 2 session.
# OpenCode 2 resume format: opencode2 --standalone --session <session_id>
# Takes $1 = session ID, $2 = JSON flags
# Output: {"command": ["env", "OPENCODE_DISABLE_AUTOUPDATE=1", ...]}
#
# `env`, not a bare `VAR=1` prefix: chat→terminal handoff POSIX-quotes every
# argv word, and a quoted assignment is a command name to the shell.
# Keep the jq defs in sync with build_launch_command.sh.

SESSION_ID="${1:?Usage: build_resume_command.sh <session_id> [flags_json]}"
FLAGS="${2:-"{}"}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER="${SCRIPT_DIR}/opencode2-launch.sh"
[ -f "$LAUNCHER" ] || LAUNCHER=""

if ! command -v jq &>/dev/null; then
  ESCAPED_SESSION_ID="$(printf '%s' "$SESSION_ID" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  echo "{\"command\": [\"env\", \"OPENCODE_DISABLE_AUTOUPDATE=1\", \"opencode2\", \"--standalone\", \"--session\", \"${ESCAPED_SESSION_ID}\"]}"
  exit 0
fi

if ! printf '%s' "$FLAGS" | jq -e 'type == "object"' >/dev/null 2>&1; then
  FLAGS='{}'
fi

jq -nc --argjson flags "$FLAGS" --arg launcher "$LAUNCHER" --arg session "$SESSION_ID" '
  def str($k): ($flags[$k] // "") | if type == "string" then . else "" end;
  def flag_on($k): ($flags[$k] | tostring) == "true";
  def effort:
    str("effort") as $e
    | if ($e | test("^[A-Za-z0-9_-]+$")) and str("model") != "" then $e else "" end;
  def code_mode:
    str("codeMode") as $c
    | if $c == "full" or $c == "repl" or $c == "agents" then $c else "" end;
  def config_args:
    (if str("model") != "" then ["--atrium-model", str("model")] else [] end)
    + (if effort != "" then ["--atrium-effort", effort] else [] end)
    + (if str("agent") != "" then ["--atrium-agent", str("agent")] else [] end)
    + (if code_mode != "" then ["--atrium-codemode", code_mode] else [] end)
    + (if flag_on("todo") then ["--atrium-todo"] else [] end)
    + (if flag_on("sessionSearch") then ["--atrium-session-search"] else [] end)
    + (if flag_on("compactionJobs") then ["--atrium-compaction-jobs"] else [] end);
  def extra_args: str("extraArgs") | split(" ") | map(select(length > 0));
  def opencode_args:
    (if flag_on("autoApprove") or $flags.permissionMode == "auto"
     then ["--auto"] else [] end)
    + ["--session", $session]
    + extra_args;
  (
    config_args as $cfg
    | if ($cfg | length) > 0 and $launcher != "" and ($launcher | test("\\s") | not) then
        ["env", "OPENCODE_DISABLE_AUTOUPDATE=1", $launcher] + $cfg + ["--"] + opencode_args
      else
        ["env", "OPENCODE_DISABLE_AUTOUPDATE=1", "opencode2", "--standalone"] + opencode_args
      end
  ) as $command
  | {$command}
'
exit 0
