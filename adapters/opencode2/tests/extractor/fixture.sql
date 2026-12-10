CREATE TABLE session_v2 (
  id TEXT PRIMARY KEY NOT NULL,
  project_id TEXT NOT NULL,
  parent_id TEXT,
  fork_session_id TEXT,
  fork_boundary TEXT,
  slug TEXT NOT NULL,
  directory TEXT NOT NULL,
  title TEXT,
  version TEXT NOT NULL,
  time_created INTEGER NOT NULL,
  time_updated INTEGER NOT NULL,
  time_archived INTEGER
);

CREATE TABLE session_message (
  id TEXT PRIMARY KEY NOT NULL,
  session_id TEXT NOT NULL,
  type TEXT NOT NULL,
  seq INTEGER NOT NULL,
  time_created INTEGER NOT NULL,
  time_updated INTEGER NOT NULL,
  data TEXT NOT NULL
);

CREATE TABLE session_part (
  message_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  type TEXT NOT NULL,
  call_id TEXT,
  time_created INTEGER NOT NULL,
  time_updated INTEGER NOT NULL,
  data TEXT NOT NULL,
  PRIMARY KEY (message_id, ordinal)
);

INSERT INTO session_v2 VALUES
('ses_v2_fixture_001', 'proj_001', NULL, NULL, NULL, 'calm-otter', '/work/proj', 'Inspect README and run tests', '2.5.1', 1796800001000, 1796800009000, NULL),
('ses_v2_fixture_child', 'proj_001', 'ses_v2_fixture_001', NULL, NULL, 'tiny-otter', '/work/proj', 'Child subagent task', '2.5.1', 1796800005000, 1796800006000, NULL),
('ses_v2_fixture_archived', 'proj_001', NULL, NULL, NULL, 'old-otter', '/work/proj', 'Archived session', '2.5.1', 1796700001000, 1796700002000, 1796750000000),
('ses_v2_fixture_other_cwd', 'proj_002', NULL, NULL, NULL, 'far-otter', '/work/other', 'Other project', '2.5.1', 1796800010000, 1796800011000, NULL);

INSERT INTO session_message VALUES
('msg_001', 'ses_v2_fixture_001', 'user', 1, 1796800001000, 1796800001000,
 '{"time":{"created":1796800001000},"text":"Read README.md and run the unit tests.","files":[]}'),
('msg_002', 'ses_v2_fixture_001', 'assistant', 2, 1796800002000, 1796800006000,
 '{"time":{"created":1796800002000,"completed":1796800006000},"agent":"build","model":{"id":"gemini-4-neon","providerID":"google-ai-plan"},"content":[],"finish":"tool-calls"}'),
('msg_003', 'ses_v2_fixture_001', 'assistant', 3, 1796800007000, 1796800009000,
 '{"time":{"created":1796800007000,"completed":1796800009000},"agent":"build","model":{"id":"gemini-4-neon","providerID":"google-ai-plan"},"content":[],"finish":"stop"}');

INSERT INTO session_part VALUES
('msg_002', 'ses_v2_fixture_001', 0, 'reasoning', NULL, 1796800002100, 1796800002500,
 '{"type":"reasoning","text":"Checking README first.","time":{"created":1796800002100,"completed":1796800002500}}'),
('msg_002', 'ses_v2_fixture_001', 1, 'tool', 'call_read_1', 1796800003000, 1796800003200,
 '{"type":"tool","id":"call_read_1","name":"read","state":{"status":"completed","input":{"path":"/work/proj/README.md"},"content":[{"type":"text","text":"1: # Project"}]},"time":{"created":1796800003000,"completed":1796800003200}}'),
('msg_002', 'ses_v2_fixture_001', 2, 'tool', 'call_shell_1', 1796800004000, 1796800005000,
 '{"type":"tool","id":"call_shell_1","name":"shell","state":{"status":"completed","input":{"command":"pytest"},"content":[{"type":"text","text":"\u001b[32m3 passed\u001b[0m"}]},"time":{"created":1796800004000,"completed":1796800005000}}'),
('msg_003', 'ses_v2_fixture_001', 0, 'text', NULL, 1796800007500, 1796800009000,
 '{"type":"text","text":"All 3 tests pass."}');
