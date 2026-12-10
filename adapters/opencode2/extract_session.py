#!/usr/bin/env python3
"""OpenCode 2 session extractor — emits canonical JSONL events from SQLite.

Reads OpenCode 2.x tables (`session_v2`, `session_message`, `session_part`)
in read-only mode so it never locks or mutates OpenCode's live database.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

ANSI_ESC = re.compile(r"\x1b\[[0-9;]*[a-zA-Z]")
DEEP_RESULT_TOOLS = {"Bash", "bash", "shell", "Shell", "Agent", "agent", "Task", "task", "execute"}


def strip_ansi(text: str) -> str:
    return ANSI_ESC.sub("", text) if text else text


def emit(event: dict) -> None:
    sys.stdout.write(json.dumps(event, ensure_ascii=False))
    sys.stdout.write("\n")


def iso_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _truncate_title(text: str, max_len: int = 120) -> str:
    text = " ".join(text.strip().split())
    return text if len(text) <= max_len else text[: max_len - 3] + "..."


def _normalize_ts(ts) -> str:
    if isinstance(ts, (int, float)) and not isinstance(ts, bool):
        seconds = ts / 1000.0 if ts > 1e11 else ts
        return datetime.fromtimestamp(seconds, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if isinstance(ts, str) and ts:
        return ts
    return ""


def _degraded(session_id: str, adapter: str, cwd: str, ts: str) -> None:
    print(f"[{adapter}] transcript format not recognized; emitting metadata only", file=sys.stderr)
    emit(
        {
            "type": "session_start",
            "session_id": session_id,
            "adapter": adapter,
            "cwd": cwd,
            "started_at": ts,
        }
    )
    emit(
        {
            "type": "session_end",
            "session_id": session_id,
            "ended_at": ts,
            "event_count": 2,
        }
    )


def _flatten_content(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, dict):
        for key in ("text", "output", "content", "message"):
            val = content.get(key)
            if isinstance(val, str) and val:
                return val
        return json.dumps(content, ensure_ascii=False)
    if not isinstance(content, list):
        return ""
    parts = []
    for block in content:
        if isinstance(block, dict):
            t = block.get("text") or block.get("content") or ""
            if isinstance(t, str):
                parts.append(t)
        elif isinstance(block, str):
            parts.append(block)
    return "\n".join(p for p in parts if p)


def _data_dir() -> Path:
    xdg = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg).expanduser() if xdg else Path.home() / ".local" / "share"
    return base / "opencode"


def _candidate_dbs() -> list[Path]:
    test_root = os.environ.get("ATRIUM_TEST_TRANSCRIPT_ROOT")
    if test_root:
        root = Path(test_root)
        if not root.is_dir():
            return []
        found = sorted(root.glob("opencode*.db"))
        if not found:
            found = sorted(root.glob("*.db"))
        return [p for p in found if p.is_file()]

    configured = os.environ.get("OPENCODE_DB")
    if configured == ":memory:":
        return []
    if configured:
        p = Path(configured).expanduser()
        path = p if p.is_absolute() else _data_dir() / p
        return [path] if path.is_file() else []

    default_db = _data_dir() / "opencode.db"
    if default_db.is_file():
        return [default_db]
    if _data_dir().is_dir():
        return sorted(p for p in _data_dir().glob("opencode*.db") if p.is_file())
    return []


def _open_readonly(db_path: Path) -> sqlite3.Connection:
    # Percent-encode '#' and '?' so sqlite URI mode handles unusual paths safely.
    encoded = str(db_path).replace("%", "%25").replace("#", "%23").replace("?", "%3F")
    conn = sqlite3.connect(f"file:{encoded}?mode=ro", uri=True, timeout=1.0)
    conn.row_factory = sqlite3.Row
    return conn


def _find_session_db(session_id: str) -> tuple[sqlite3.Connection, sqlite3.Row] | None:
    for db_path in _candidate_dbs():
        try:
            conn = _open_readonly(db_path)
        except sqlite3.Error:
            continue
        try:
            cols = {r["name"] for r in conn.execute("PRAGMA table_info(session_v2)")}
            if "id" not in cols:
                conn.close()
                continue
            row = conn.execute("SELECT * FROM session_v2 WHERE id = ?", (session_id,)).fetchone()
            if row is not None:
                return conn, row
            conn.close()
        except sqlite3.Error:
            conn.close()
            continue
    return None


def _truncate_args(args: dict, depth: str) -> dict:
    if depth != "standard":
        return args
    return {
        k: (v[:500] + "..." if isinstance(v, str) and len(v) > 500 else v)
        for k, v in args.items()
    }


def extract(
    conn: sqlite3.Connection,
    session_row: sqlite3.Row,
    session_id: str,
    adapter: str,
    cwd: str,
    depth: str,
) -> None:
    row_keys = set(session_row.keys())
    effective_cwd = cwd or (session_row["directory"] if "directory" in row_keys and session_row["directory"] else "")
    started_at = _normalize_ts(session_row["time_created"] if "time_created" in row_keys else None) or iso_now()
    last_at = _normalize_ts(session_row["time_updated"] if "time_updated" in row_keys else None) or started_at
    title = session_row["title"] if "title" in row_keys else None

    tables = {
        r["name"]
        for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
    }

    session_start = {
        "type": "session_start",
        "session_id": session_id,
        "adapter": adapter,
        "cwd": effective_cwd,
        "started_at": started_at,
    }
    if isinstance(title, str) and title.strip():
        session_start["title"] = _truncate_title(title)
    elif "session_message" in tables:
        first_user = conn.execute(
            "SELECT data FROM session_message WHERE session_id = ? AND type = 'user' "
            "ORDER BY seq ASC, time_created ASC, id ASC LIMIT 1",
            (session_id,),
        ).fetchone()
        if first_user and first_user["data"]:
            try:
                data = json.loads(first_user["data"])
                text = _flatten_content(data.get("text") or data.get("content")) if isinstance(data, dict) else ""
                if text.strip():
                    session_start["title"] = _truncate_title(text)
            except (TypeError, json.JSONDecodeError):
                pass

    emit(session_start)
    emitted = 1

    if depth == "quick":
        emit(
            {
                "type": "session_end",
                "session_id": session_id,
                "ended_at": last_at,
                "event_count": emitted + 1,
            }
        )
        return

    messages = []
    if "session_message" in tables:
        messages = conn.execute(
            "SELECT id, type, seq, time_created, time_updated, data "
            "FROM session_message WHERE session_id = ? ORDER BY seq ASC, time_created ASC, id ASC",
            (session_id,),
        ).fetchall()

    parts_by_message: dict[str, list[sqlite3.Row]] = {}
    if "session_part" in tables:
        for part in conn.execute(
            "SELECT message_id, ordinal, type, call_id, time_created, time_updated, data "
            "FROM session_part WHERE session_id = ? ORDER BY message_id ASC, ordinal ASC",
            (session_id,),
        ):
            parts_by_message.setdefault(part["message_id"], []).append(part)

    call_counter = 0
    for m in messages:
        mtype = m["type"]
        try:
            mdata = json.loads(m["data"]) if m["data"] else {}
        except (TypeError, json.JSONDecodeError):
            mdata = {}
        if not isinstance(mdata, dict):
            mdata = {}

        time_block = mdata.get("time") if isinstance(mdata.get("time"), dict) else {}
        ts = _normalize_ts(time_block.get("created") or m["time_created"]) or last_at
        if ts:
            last_at = ts

        if mtype == "user":
            text = _flatten_content(mdata.get("text") or mdata.get("content"))
            if text.strip():
                emit({"type": "prose", "role": "user", "text": text.strip(), "at": ts})
                emitted += 1
        elif mtype == "assistant":
            msg_parts = parts_by_message.get(m["id"], [])
            emitted_any_text = False
            for part in msg_parts:
                ptype = part["type"]
                try:
                    pdata = json.loads(part["data"]) if part["data"] else {}
                except (TypeError, json.JSONDecodeError):
                    pdata = {}
                if not isinstance(pdata, dict):
                    pdata = {}
                ptime = pdata.get("time") if isinstance(pdata.get("time"), dict) else {}
                pts = _normalize_ts(ptime.get("created") or part["time_created"]) or ts
                if pts:
                    last_at = pts

                if ptype == "text":
                    text = pdata.get("text") or ""
                    if isinstance(text, str) and text.strip():
                        emit({"type": "prose", "role": "assistant", "text": text.strip(), "at": pts})
                        emitted += 1
                        emitted_any_text = True
                elif ptype == "tool":
                    call_counter += 1
                    tool_name = pdata.get("name") or pdata.get("tool") or "unknown"
                    state = pdata.get("state") if isinstance(pdata.get("state"), dict) else {}
                    raw_input = state.get("input") if "input" in state else pdata.get("input") or {}
                    if isinstance(raw_input, str):
                        try:
                            raw_input = json.loads(raw_input)
                        except json.JSONDecodeError:
                            raw_input = {"raw": raw_input}
                    if not isinstance(raw_input, dict):
                        raw_input = {"value": raw_input}
                    call_id = pdata.get("id") or part["call_id"] or f"call_{call_counter}"
                    emit(
                        {
                            "type": "tool_use",
                            "tool": str(tool_name),
                            "input": _truncate_args(raw_input, depth),
                            "at": pts,
                            "id": str(call_id),
                        }
                    )
                    emitted += 1

                    if depth == "deep" and str(tool_name) in DEEP_RESULT_TOOLS:
                        status = state.get("status")
                        is_error = status == "error"
                        if is_error:
                            result_text = _flatten_content(state.get("error") or state.get("content") or "")
                        else:
                            result_text = _flatten_content(state.get("content") or state.get("output") or "")
                        if result_text or is_error:
                            result_ts = _normalize_ts(ptime.get("completed") or part["time_updated"]) or pts
                            emit(
                                {
                                    "type": "tool_result",
                                    "tool": str(tool_name),
                                    "tool_use_id": str(call_id),
                                    "text": strip_ansi(result_text),
                                    "at": result_ts,
                                    "is_error": is_error,
                                }
                            )
                            emitted += 1

            # Fallback if an assistant message stored inline content without session_part rows.
            if not emitted_any_text and mdata.get("content"):
                text = _flatten_content(mdata.get("content"))
                if text.strip():
                    emit({"type": "prose", "role": "assistant", "text": text.strip(), "at": ts})
                    emitted += 1

    emit(
        {
            "type": "session_end",
            "session_id": session_id,
            "ended_at": last_at,
            "event_count": emitted + 1,
        }
    )


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--session-id", required=True)
    p.add_argument("--adapter", default="opencode2")
    p.add_argument("--cwd", default="")
    p.add_argument("--depth", default="standard", choices=["quick", "standard", "deep"])
    args = p.parse_args()

    found = _find_session_db(args.session_id)
    if found is None:
        print(f"extract_session: session not found: {args.session_id}", file=sys.stderr)
        return 1

    conn, row = found
    try:
        extract(conn, row, args.session_id, args.adapter, args.cwd, args.depth)
    except OSError as exc:
        print(f"extract_session: IO error: {exc}", file=sys.stderr)
        return 3
    except Exception as exc:  # noqa: BLE001
        print(f"[{args.adapter}] degraded path (exception): {exc}", file=sys.stderr)
        _degraded(args.session_id, args.adapter, args.cwd, iso_now())
        return 0
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
