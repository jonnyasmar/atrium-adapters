#!/usr/bin/env bash
set -euo pipefail

# extract_session.sh — Usage extractor entry point for Devin CLI.
# Reads measured per-request token counters from Devin's local SQLite store
# (~/.local/share/devin/cli/sessions.db).

find_python() {
  local name path
  for name in python3 python py; do
    hash "$name" 2>/dev/null || continue
    path="$name"
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      path="${BASH_CMDS[$name]:-$name}"
      shopt -s nocasematch
      case "$path" in
        */microsoft/windowsapps/*)
          shopt -u nocasematch
          continue
          ;;
      esac
      shopt -u nocasematch
    fi
    PYTHON=("$path")
    [ "$name" != py ] || PYTHON+=(-3)
    return 0
  done
  return 1
}

if ! find_python; then
  echo "extract_session: no runnable Python 3 (tried python3, python, py -3)" >&2
  exit 3
fi

if [[ "${1:-}" == "--usage" ]]; then
  shift
  exec "${PYTHON[@]}" "$(dirname "$0")/extract_session_usage.py" --usage "$@"
fi

echo "extract_session: devin currently supports --usage mode only" >&2
exit 10
