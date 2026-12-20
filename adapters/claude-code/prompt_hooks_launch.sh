#!/usr/bin/env bash
# shellcheck disable=SC2034 # PROMPT_HOOKS_* are read by the sourcing script.
# prompt_hooks_launch.sh — sourced by build_launch_command.sh and
# build_resume_command.sh (they define json_escape first).
#
# hooks.sh keeps atrium's synchronous UserPromptSubmit hooks out of
# settings.json, so Claude's native quick reply stays on in chat panes, and
# writes them to ~/.claude/atrium-prompt-hooks.json instead. A terminal pane
# atrium launches loads them from there with `--settings`, and
# ATRIUM_CLAUDE_PROMPT_HOOKS=1 stands down the async copies settings.json keeps.
#
# atrium_prompt_hooks_launch <extra-args>
#   Sets PROMPT_HOOKS_ENV (an argv fragment for before `claude`) and
#   PROMPT_HOOKS_ARGS (one for after it), each "" or starting with ", ".
#   Both stay empty when hooks.sh hasn't written the file, or when the
#   person's own launch args already pass `--settings`, which Claude reads
#   only once: that pane keeps the async copies and gets its prompt context
#   a step late. On Windows they also stay empty when the file has no plain
#   path (see atrium_windows_plain_path), for the same fallback.
atrium_prompt_hooks_launch() {
  local extra="$1" file="${HOME}/.claude/atrium-prompt-hooks.json" arg
  PROMPT_HOOKS_ENV=""
  PROMPT_HOOKS_ARGS=""
  [ -f "$file" ] || return 0
  # Split the way the launch scripts split extraArgs into argv.
  for arg in $extra; do
    case "$arg" in
      --settings | --settings=*) return 0 ;;
    esac
  done
  # The pane's shell (Git Bash by default) reads the joined argv, so the path
  # must be plain words: `cygpath -w` backslashes are escapes there and a space
  # splits the argument. Native claude.exe reads the forward-slash form.
  if command -v cygpath >/dev/null 2>&1; then
    # shellcheck source=../shared/windows-hook-command.sh
    . "$(atrium_prompt_hooks_shared_dir)/windows-hook-command.sh"
    file="$(atrium_windows_plain_path "$file")" || return 0
  fi
  PROMPT_HOOKS_ENV=', "ATRIUM_CLAUDE_PROMPT_HOOKS=1"'
  PROMPT_HOOKS_ARGS=", \"--settings\", \"$(json_escape "$file")\""
}

# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
# and `..` through it resolves physically, so find shared/ from the logical
# path (as hooks.sh does).
atrium_prompt_hooks_shared_dir() {
  local dir
  dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  case "$dir" in
    */.managed/*/generations/*) printf '%s/shared' "${dir%/.managed/*}" ;;
    *) printf '%s/shared' "${dir%/*}" ;;
  esac
}
