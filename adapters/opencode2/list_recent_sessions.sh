#!/usr/bin/env bash
set -euo pipefail

# list_recent_sessions.sh — List recent OpenCode 2 sessions for a CWD.
# Takes $1 = CWD
# Output: {"sessions": [{id, name, cwd, lastActive, sourcePath}, ...]}
#
# OpenCode 2.x stores sessions in SQLite (`session_v2` / `session_message`) at
# `${OPENCODE_DB}` or `${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db`.
# Always opens the database read-only so it never contends with or mutates
# OpenCode 2's active WAL / OAuth credentials table.

CWD="${1:?Usage: list_recent_sessions.sh <cwd>}"
DATA_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/opencode"

if [ ! -d "$DATA_DIR" ] && [ -z "${OPENCODE_DB:-}" ]; then
  echo '{"sessions": []}'
  exit 0
fi

# Resolve a runnable Python 3 into PYTHON. On Windows `python3` is often the
# Microsoft Store app-execution alias (...\Microsoft\WindowsApps\python3): it
# exists but runs nothing, while python.org and conda installs answer to
# `python` or the `py -3` launcher.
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
  echo "list_recent_sessions: no runnable Python 3 (tried python3, python, py -3)" >&2
  echo '{"sessions": []}'
  exit 0
fi

if ! "${PYTHON[@]}" - "$CWD" "$DATA_DIR" <<'PYEOF'
from __future__ import annotations

import json
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional
from urllib.parse import quote

cwd = sys.argv[1]
data_dir = Path(sys.argv[2])


def resolve_db() -> Optional[Path]:
    configured = os.environ.get("OPENCODE_DB")
    if configured == ":memory:":
        return None
    if configured:
        p = Path(configured).expanduser()
        return p if p.is_absolute() else data_dir / p
    return data_dir / "opencode.db"


def normalize_path(value: str) -> str:
    if not value:
        return ""
    s = value
    if s.startswith("\\\\?\\"):
        s = s[4:]
    if len(s) >= 2 and s[1] == ":" and s[0].isalpha():
        s = s.replace("\\", "/").rstrip("/")
        return s.lower()
    try:
        if os.path.exists(s):
            s = os.path.realpath(s)
    except OSError:
        pass
    return s.rstrip("/") or "/"


def iso(ts) -> str:
    if isinstance(ts, (int, float)):
        seconds = ts / 1000.0 if ts > 1e11 else ts
        return datetime.fromtimestamp(seconds, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if isinstance(ts, str) and ts:
        return ts
    return ""


def truncate(text: str, limit: int = 120) -> str:
    text = " ".join(text.split())
    return text if len(text) <= limit else text[: limit - 3] + "..."


def run() -> None:
    db_path = resolve_db()
    if db_path is None or not db_path.is_file():
        print(json.dumps({"sessions": []}))
        return

    uri = f"file:{quote(str(db_path), safe='/')}?mode=ro"
    try:
        conn = sqlite3.connect(uri, uri=True, timeout=0.5)
    except sqlite3.Error as exc:
        print(f"list_recent_sessions: cannot open {db_path}: {exc}", file=sys.stderr)
        print(json.dumps({"sessions": []}))
        return

    try:
        conn.row_factory = sqlite3.Row
        cols = {r["name"] for r in conn.execute("PRAGMA table_info(session_v2)")}
        if not {"id", "directory", "time_updated"} <= cols:
            print(json.dumps({"sessions": []}))
            return

        where = []
        if "parent_id" in cols:
            where.append("(parent_id IS NULL OR parent_id = '')")
        if "time_archived" in cols:
            where.append("time_archived IS NULL")
        title_col = "title" if "title" in cols else "NULL AS title"
        created_col = "time_created" if "time_created" in cols else "time_updated AS time_created"

        # Fast path: filter in SQL against exact raw cwd, stripped cwd, and realpath.
        candidates = []
        for candidate in (cwd, cwd.rstrip("/") or "/", normalize_path(cwd)):
            if candidate and candidate not in candidates:
                candidates.append(candidate)
        try:
            if os.path.exists(cwd):
                real = os.path.realpath(cwd)
                if real and real not in candidates:
                    candidates.append(real)
        except OSError:
            pass

        placeholders = ", ".join("?" for _ in candidates)
        fast_where = where + [f"directory IN ({placeholders})"]
        fast_sql = (
            f"SELECT id, directory, {title_col}, {created_col}, time_updated "
            f"FROM session_v2 WHERE {' AND '.join(fast_where)} "
            f"ORDER BY time_updated DESC, id DESC LIMIT 20"
        )
        matched = list(conn.execute(fast_sql, candidates))

        # Fallback scan only on a miss (e.g. symlinked directory stored under a
        # different spelling, or Windows drive-letter/separator mismatch).
        if not matched:
            target_cwd = normalize_path(cwd)
            where_sql = (" WHERE " + " AND ".join(where)) if where else ""
            cursor = conn.execute(
                f"SELECT id, directory, {title_col}, {created_col}, time_updated "
                f"FROM session_v2{where_sql} ORDER BY time_updated DESC, id DESC"
            )
            for row in cursor:
                if normalize_path(row["directory"] or "") != target_cwd:
                    continue
                matched.append(row)
                if len(matched) >= 20:
                    break

        has_messages = bool(
            conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='session_message'"
            ).fetchone()
        )

        sessions = []
        for row in matched:
            sid = row["id"]
            title = row["title"]
            if (not isinstance(title, str) or not title.strip()) and has_messages:
                msg = conn.execute(
                    "SELECT data FROM session_message WHERE session_id = ? AND type = 'user' "
                    "ORDER BY seq ASC, time_created ASC LIMIT 1",
                    (sid,),
                ).fetchone()
                if msg and msg["data"]:
                    try:
                        data = json.loads(msg["data"])
                        text = data.get("text") if isinstance(data, dict) else None
                        if isinstance(text, str) and text.strip():
                            title = truncate(text)
                    except (TypeError, json.JSONDecodeError):
                        pass
            updated = row["time_updated"] or row["time_created"]
            sessions.append(
                {
                    "id": sid,
                    "name": title.strip() if isinstance(title, str) and title.strip() else None,
                    "cwd": cwd,
                    "lastActive": iso(updated),
                    "sourcePath": str(db_path),
                }
            )

        print(json.dumps({"sessions": sessions}))
    finally:
        conn.close()


try:
    run()
except Exception as exc:
    print(f"list_recent_sessions: {type(exc).__name__}: {exc}", file=sys.stderr)
    print(json.dumps({"sessions": []}))
PYEOF
then
  echo "list_recent_sessions: Python helper failed" >&2
  echo '{"sessions": []}'
fi

exit 0
