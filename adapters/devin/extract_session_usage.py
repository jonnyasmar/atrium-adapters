import json
import os
import sys
from pathlib import Path

USAGE_OUTPUT_VERSION = 1

EFFORT_SUFFIXES = ('minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra')


def shared_dir():
    # <data>/adapters/<name> links to .managed/<name>/generations/<id>, whose
    # resolved parent is not the adapters dir: try the logical path first.
    for adapter in (Path(os.path.abspath(__file__)).parent, Path(__file__).resolve().parent):
        parts = adapter.parts
        managed = len(parts) > 4 and parts[-4] == '.managed' and parts[-2] == 'generations'
        shared = (Path(*parts[:-4]) if managed else adapter.parent) / 'shared'
        if shared.is_dir():
            return str(shared)
    sys.exit(f'extract_session: no shared/ runtime found from {__file__}')


sys.path.insert(0, shared_dir())
from sqlite_usage import count, main, usage_roots

MESSAGE_COLUMNS = {'row_id', 'session_id', 'chat_message', 'created_at'}
SESSION_COLUMNS = {'id', 'model'}


def data_directory():
    configured = os.environ.get('DEVIN_SESSIONS_DIR')
    if configured:
        return Path(configured).expanduser()
    xdg = os.environ.get('XDG_DATA_HOME')
    base = Path(xdg).expanduser() if xdg else Path.home() / '.local' / 'share'
    return base / 'devin' / 'cli'


def database_files(root, recursive):
    if root.is_file() and root.suffix == '.db':
        return [root]
    if not root.is_dir():
        return []
    if recursive:
        return [path for path in root.rglob('*.db') if path.is_file()]
    candidate = root / 'sessions.db'
    return [candidate] if candidate.is_file() else []


def extract_effort(model):
    if not isinstance(model, str):
        return None
    lower = model.strip().lower()
    if '-' not in lower:
        return None
    _, suffix = lower.rsplit('-', 1)
    return suffix if suffix in EFFORT_SUFFIXES else None


class DevinUsage:
    initial_resume = 'row:0'

    def discover(self, since):
        test_root = os.environ.get('ATRIUM_TEST_TRANSCRIPT_ROOT')
        if test_root:
            root = Path(test_root)
            if not root.is_absolute():
                raise ValueError('ATRIUM_TEST_TRANSCRIPT_ROOT must be absolute')
            return sorted(set(database_files(root, True)), key=str)

        candidates = list(database_files(data_directory(), False))
        for root in usage_roots():
            candidates.extend(database_files(root, True))
        return sorted({path.absolute() for path in candidates if path.is_file()}, key=str)

    def has_usage_schema(self, conn):
        msg_cols = {row['name'] for row in conn.execute('PRAGMA table_info(message_nodes)')}
        sess_cols = {row['name'] for row in conn.execute('PRAGMA table_info(sessions)')}
        return MESSAGE_COLUMNS <= msg_cols and SESSION_COLUMNS <= sess_cols

    def select(self, conn, resume):
        last = conn.execute('SELECT MAX(row_id) FROM message_nodes').fetchone()
        max_row = int(last[0]) if last and last[0] is not None else 0
        start, reset = 0, False
        if resume is not None:
            try:
                prefix, raw = resume.split(':', 1)
                start = int(raw)
                if prefix != 'row' or start < 0:
                    raise ValueError()
                if start > max_row:
                    start, reset = 0, True
            except (ValueError, TypeError):
                start, reset = 0, True
        # Filter in SQL so user prompts, assistant prose, and tool output never
        # cross into Python; only assistant `$.metadata` (and a trailing
        # max_row sentinel so the resume cursor advances past non-assistant
        # rows) is read.
        cursor = conn.execute(
            'SELECT m.row_id, m.session_id, m.created_at, s.model AS session_model, '
            'CASE WHEN m.chat_message IS NULL OR m.chat_message = \'\' THEN 1 '
            'ELSE json_valid(m.chat_message) END AS msg_valid, '
            'CASE WHEN m.chat_message IS NOT NULL AND m.chat_message != \'\' '
            'AND json_valid(m.chat_message) '
            'AND json_extract(m.chat_message, \'$.role\') = \'assistant\' '
            'THEN json_extract(m.chat_message, \'$.metadata\') END AS meta_json '
            'FROM message_nodes m '
            'LEFT JOIN sessions s ON s.id = m.session_id '
            'WHERE m.row_id > ? '
            'AND (m.row_id = ? '
            'OR (m.chat_message IS NOT NULL AND m.chat_message != \'\' '
            'AND (NOT json_valid(m.chat_message) '
            'OR json_extract(m.chat_message, \'$.role\') = \'assistant\'))) '
            'ORDER BY m.row_id',
            (start, max_row),
        )
        return cursor, reset

    def resume_after(self, row):
        return f"row:{int(row['row_id'])}"

    def event(self, row, item):
        if not row['msg_valid']:
            raise ValueError('message_nodes.chat_message is invalid JSON')
        raw_meta = row['meta_json']
        if not isinstance(raw_meta, str) or not raw_meta:
            return None
        try:
            meta = json.loads(raw_meta)
        except (TypeError, json.JSONDecodeError):
            raise ValueError('message_nodes.chat_message metadata is invalid JSON')
        if not isinstance(meta, dict):
            return None
        metrics = meta.get('metrics')
        if not isinstance(metrics, dict):
            return None
        inp = count(metrics.get('input_tokens'))
        out = count(metrics.get('output_tokens'))
        cache_read = count(metrics.get('cache_read_tokens'))
        cache_write_5m = count(metrics.get('cache_creation_tokens'))
        if inp + out + cache_read + cache_write_5m == 0:
            return None
        session_id = row['session_id']
        if not isinstance(session_id, str) or not session_id:
            raise ValueError('assistant message has no session_id')
        model = meta.get('generation_model') or row['session_model'] or '__none'
        if not isinstance(model, str) or not model.strip():
            model = '__none'
        req_id = meta.get('request_id')
        if isinstance(req_id, str) and req_id.strip():
            dedupe = f'devin:{session_id}:{req_id.strip()}'
        else:
            dedupe = f"devin:{session_id}:row:{int(row['row_id'])}"
        at = meta.get('created_at') or row['created_at']
        result = dict(
            type='usage',
            at=at,
            session_id=session_id,
            model=model,
            dedupe=dedupe,
            tokens=dict(
                input=inp,
                output=out,
                cache_read=cache_read,
                cache_write_5m=cache_write_5m,
                cache_write_1h=0,
                reasoning=0,
            ),
            tier=None,
            cost_usd=None,
            subagent=False,
            agent_id=None,
            fork_of=None,
        )
        effort = extract_effort(model)
        if effort is not None:
            result['effort'] = effort
        return result


if __name__ == '__main__':
    sys.exit(main(DevinUsage()))
