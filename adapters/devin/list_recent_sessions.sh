#!/usr/bin/env bash
set -euo pipefail

# List Devin sessions for the requested cwd from the local SQLite store.
# Prefer `devin list --format json` when available; fall back to sessions.db
# so the resume picker still works without a PATH'd binary.

REQUESTED_CWD="${1:-$PWD}"

resolve_db() {
  if [[ -n "${DEVIN_SESSIONS_DIR:-}" ]]; then
    if [[ -f "${DEVIN_SESSIONS_DIR}/sessions.db" ]]; then
      printf '%s\n' "${DEVIN_SESSIONS_DIR}/sessions.db"
      return
    fi
    if [[ -f "${DEVIN_SESSIONS_DIR}" ]]; then
      printf '%s\n' "${DEVIN_SESSIONS_DIR}"
      return
    fi
  fi
  local xdg="${XDG_DATA_HOME:-$HOME/.local/share}"
  printf '%s\n' "${xdg}/devin/cli/sessions.db"
}

DB_PATH="$(resolve_db)"

# Try the CLI first (cwd-scoped, includes titles the CLI prefers).
if command -v devin >/dev/null 2>&1; then
  cli_json="$(
    (cd "$REQUESTED_CWD" && DEVIN_PROCESS_MODEL=in-process devin list --format json --process-model in-process 2>/dev/null) \
      || (cd "$REQUESTED_CWD" && devin list --format json 2>/dev/null) \
      || true
  )"
  if printf '%s' "$cli_json" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf '%s' "$cli_json" | jq -c --arg source "$DB_PATH" '
      {
        sessions: [
          .[]
          | {
              id: (.id // .session_id // .sessionId // empty),
              name: (.title // .name // "Devin session"),
              cwd: (.working_directory // .cwd // .workingDirectory // ""),
              lastActive: (
                (.last_activity_at // .lastActivityAt // .updated_at // .updatedAt // "")
                | if type == "number" then
                    (if . > 1e12 then (. / 1000 | floor) else . end
                     | strftime("%Y-%m-%dT%H:%M:%SZ"))
                  else .
                  end
              )
            }
          | select(.id != null and .id != "")
          | if ($source | length) > 0 and ($source | test(".")) then . + {sourcePath: $source} else . end
        ]
      }
    ' 2>/dev/null && exit 0
  fi
fi

if [[ ! -f "$DB_PATH" ]]; then
  printf '{"sessions":[]}\n'
  exit 0
fi

if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "list_recent_sessions: sqlite3 not found; cannot read $DB_PATH" >&2
  printf '{"sessions":[]}\n'
  exit 0
fi

# Resolve requested cwd for path comparison.
RESOLVED_CWD="$(cd "$REQUESTED_CWD" 2>/dev/null && pwd -P || printf '%s' "$REQUESTED_CWD")"

sqlite3 -json "$DB_PATH" "
  SELECT id, title, working_directory, last_activity_at, model
  FROM sessions
  WHERE hidden = 0
  ORDER BY last_activity_at DESC
  LIMIT 100;
" 2>/dev/null | jq -c --arg cwd "$RESOLVED_CWD" --arg source "$DB_PATH" '
  def iso:
    if type == "number" then
      (if . > 1e12 then (. / 1000 | floor) else . end | strftime("%Y-%m-%dT%H:%M:%SZ"))
    elif type == "string" and length > 0 then .
    else ""
    end;
  {
    sessions: [
      (. // [])[]
      | select((.working_directory // "") == $cwd)
      | {
          id: .id,
          name: (.title // "Devin session"),
          cwd: .working_directory,
          lastActive: (.last_activity_at | iso),
          sourcePath: $source
        }
    ] | .[0:20]
  }
' 2>/dev/null || printf '{"sessions":[]}\n'
