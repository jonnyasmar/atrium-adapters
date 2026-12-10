#!/usr/bin/env bash
set -euo pipefail

# build_launch_command.sh — Build the command to launch OpenCode 2.
# OpenCode 2.x always receives `--standalone` so each terminal pane runs its
# own private server instead of sharing `opencode serve --service`.
#
# OpenCode 2.x removed root TUI `--model` and `--agent` flags (they exit 1).
# Model, reasoning effort (`model#variant`), default agent, and 2.x experimental
# features (Code Mode, todo, sessionSearch, compactionJobs) therefore ride via
# `opencode2-launch.sh`, which merges them into OPENCODE_CONFIG_CONTENT before
# exec'ing `opencode2 --standalone`.
#
# Takes $1 = JSON flags from launcher options
# Output: {"command": ["env", "OPENCODE_DISABLE_AUTOUPDATE=1", ...]}
#
# The jq filter is one parenthesised expression: atrium's script PATH prefers
# /usr/bin/jq (Apple 1.7.1), which rejects ungrouped multi-line `+` chains.
# Keep the defs in sync with build_resume_command.sh.

FLAGS="${1:-"{}"}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER="${SCRIPT_DIR}/opencode2-launch.sh"
[ -f "$LAUNCHER" ] || LAUNCHER=""

if ! command -v jq &>/dev/null; then
  echo '{"command": ["env", "OPENCODE_DISABLE_AUTOUPDATE=1", "opencode2", "--standalone"]}'
  exit 0
fi

if ! printf '%s' "$FLAGS" | jq -e 'type == "object"' >/dev/null 2>&1; then
  FLAGS='{}'
fi

jq -nc --argjson flags "$FLAGS" --arg launcher "$LAUNCHER" '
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
