CREATE TABLE sessions (
    id TEXT PRIMARY KEY,
    model TEXT
);
CREATE TABLE message_nodes (
    row_id INTEGER PRIMARY KEY,
    session_id TEXT NOT NULL,
    chat_message TEXT NOT NULL,
    created_at INTEGER NOT NULL
);

INSERT INTO sessions (id, model) VALUES
    ('invented-swe-session', 'swe-2-high'),
    ('invented-opus-session', 'claude-opus-5-5-medium');

-- Non-assistant rows and assistant rows without metrics are ignored.
INSERT INTO message_nodes (row_id, session_id, chat_message, created_at) VALUES
    (1, 'invented-swe-session', '{"role":"user","content":"hello"}', 1796800000),
    (2, 'invented-swe-session', '{"role":"assistant","content":"draft"}', 1796800001),
    (3, 'invented-swe-session', '{"role":"assistant","content":"done","metadata":{"request_id":"req-1","generation_model":"swe-2-high","created_at":"2026-12-09T10:00:05.123Z","metrics":{"input_tokens":420,"output_tokens":180,"cache_read_tokens":12000,"cache_creation_tokens":null}}}', 1796800005),
    -- Duplicate request_id folds to max per field.
    (4, 'invented-swe-session', '{"role":"assistant","content":"done","metadata":{"request_id":"req-1","generation_model":"swe-2-high","created_at":"2026-12-09T10:00:05.123Z","metrics":{"input_tokens":420,"output_tokens":210,"cache_read_tokens":12000,"cache_creation_tokens":0}}}', 1796800006),
    -- Fallback to sessions.model and row_id dedupe when generation_model/request_id are omitted.
    (5, 'invented-opus-session', '{"role":"assistant","content":"ok","metadata":{"metrics":{"input_tokens":100,"output_tokens":50,"cache_read_tokens":500,"cache_creation_tokens":25}}}', 1796800010);
