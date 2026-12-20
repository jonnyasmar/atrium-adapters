#!/usr/bin/env bash
set -euo pipefail

ADAPTER_DIR="$(cd "$(dirname "$0")/../../.." && pwd)"
python3 - "$ADAPTER_DIR" <<'PYTEST'
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

adapter = Path(sys.argv[1])
fixture_sql = adapter / 'tests/extractor/usage/fixture.sql'
assert json.loads((adapter / 'adapter.json').read_text())['sessionExtractor']['usage']['batch']

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    db_path = root / 'sessions.db'
    conn = sqlite3.connect(db_path)
    conn.executescript(fixture_sql.read_text())
    conn.commit()
    conn.close()

    env = dict(os.environ, ATRIUM_TEST_TRANSCRIPT_ROOT=str(root))
    command = ['bash', str(adapter / 'extract_session.sh'), '--usage']

    def run(*args, data=''):
        return subprocess.run(
            command + list(args),
            input=data,
            text=True,
            capture_output=True,
            env=env,
            check=True,
        )

    listed = [json.loads(line) for line in run('--list').stdout.splitlines()]
    assert len(listed) == 1
    assert Path(listed[0]['path']).resolve() == db_path.resolve()
    assert not run('--list', '--since', '9999999999').stdout

    req = json.dumps({'path': str(db_path), 'session_id': None, 'resume': None}) + '\n'
    rows = [json.loads(line) for line in run('--batch', data=req).stdout.splitlines()]
    usage_rows = [r for r in rows if r['type'] == 'usage']
    checkpoints = [r for r in rows if r['type'] == 'checkpoint']
    assert len(checkpoints) == 1
    assert checkpoints[0]['complete'] is True
    assert checkpoints[0]['resume'] == 'row:5'
    assert checkpoints[0]['malformed'] == 0
    assert len(usage_rows) == 2

    by_dedupe = {r['dedupe']: r for r in usage_rows}
    req1 = by_dedupe['devin:invented-swe-session:req-1']
    assert req1['model'] == 'swe-2-high'
    assert req1['effort'] == 'high'
    assert req1['tokens'] == {
        'input': 420,
        'output': 210,
        'cache_read': 12000,
        'cache_write_5m': 0,
        'cache_write_1h': 0,
        'reasoning': 0,
    }
    row5 = by_dedupe['devin:invented-opus-session:row:5']
    assert row5['model'] == 'claude-opus-5-5-medium'
    assert row5['effort'] == 'medium'
    assert row5['tokens'] == {
        'input': 100,
        'output': 50,
        'cache_read': 500,
        'cache_write_5m': 25,
        'cache_write_1h': 0,
        'reasoning': 0,
    }

    # Incremental resume from row:5 emits 0 usage events and advances cleanly.
    req2 = json.dumps({'path': str(db_path), 'session_id': None, 'resume': 'row:5'}) + '\n'
    rows2 = [json.loads(line) for line in run('--batch', data=req2).stdout.splitlines()]
    assert [r for r in rows2 if r['type'] == 'usage'] == []
    assert rows2[-1]['type'] == 'checkpoint' and rows2[-1]['resume'] == 'row:5'

    # Appending row 6 only emits row 6 on resume from row:5.
    conn = sqlite3.connect(db_path)
    conn.execute(
        "INSERT INTO message_nodes (row_id, session_id, chat_message, created_at) VALUES (6, 'invented-swe-session', ?, 1796800020)",
        (json.dumps({
            'role': 'assistant',
            'content': 'next',
            'metadata': {
                'request_id': 'req-6',
                'generation_model': 'swe-2-1-low',
                'created_at': '2026-12-09T10:00:20.000Z',
                'metrics': {'input_tokens': 10, 'output_tokens': 20, 'cache_read_tokens': 30, 'cache_creation_tokens': 0},
            },
        }),),
    )
    conn.commit()
    conn.close()
    rows3 = [json.loads(line) for line in run('--batch', data=req2).stdout.splitlines()]
    u3 = [r for r in rows3 if r['type'] == 'usage']
    assert len(u3) == 1 and u3[0]['dedupe'] == 'devin:invented-swe-session:req-6'
    assert rows3[-1]['resume'] == 'row:6'

print('devin: usage extractor discovery, folding, fallback, and incremental resume passed')
PYTEST
