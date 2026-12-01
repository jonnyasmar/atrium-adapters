#!/usr/bin/env bash
set -euo pipefail

SESSION_ID="${1:?Usage: build_resume_command.sh <session-id> [flags-json]}"
FLAGS="${2:-"{}"}"

# shellcheck source=resolve-model.sh
source "$(dirname "${BASH_SOURCE[0]}")/resolve-model.sh"
devin_resolve_model "$FLAGS"

jq -cn --arg session "$SESSION_ID" --argjson flags "$FLAGS" '
  def extra_args:
    ($flags.extraArgs // "")
    | if type != "string" then "" else . end
    | gsub("^\\s+|\\s+$"; "")
    | if length == 0 then [] else split(" ") | map(select(length > 0)) end;

  def permission_mode:
    if $flags.dangerouslySkipPermissions == true
      or $flags.yolo == true
      or (($flags.permissionMode // "") == "dangerous")
      or (($flags.permissionMode // "") == "yolo")
      or (($flags.permissionMode // "") == "bypass")
    then "dangerous"
    elif (($flags.permissionMode // "") | type == "string" and length > 0)
    then $flags.permissionMode
    else ""
    end;

  # --model on resume switches the resumed conversation; omit to keep the
  # session'\''s saved model (matches `devin --help`).
  (
    ["devin", "--resume", $session]
    + (if (($flags.model // "") | type == "string" and length > 0)
       then ["--model", $flags.model] else [] end)
    + (if (permission_mode | length) > 0
       then ["--permission-mode", permission_mode] else [] end)
    + (if $flags.sandbox == true then ["--sandbox"] else [] end)
    + (if $flags.cloud == true then ["--cloud"] else [] end)
    + extra_args
  ) as $command
  | {$command}
'
