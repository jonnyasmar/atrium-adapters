#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_HOME="$(mktemp -d /tmp/atrium-list-sessions.XXXXXX)"
WORKSPACE="${FIXTURE_HOME}/workspace"
FAILURES=0

trap 'rm -rf "$FIXTURE_HOME"' EXIT

for dependency in jq perl python3 sqlite3; do
  if ! command -v "$dependency" >/dev/null 2>&1; then
    printf '[FAIL] missing test dependency: %s\n' "$dependency"
    exit 1
  fi
done

mkdir -p "$WORKSPACE"

assert_source_path() {
  local label="$1"
  local expected="$2"
  shift 2

  local output actual
  if ! output="$("$@")"; then
    printf '[FAIL] %s enumerator exited unsuccessfully\n' "$label"
    FAILURES=$((FAILURES + 1))
    return
  fi

  if ! actual="$(jq -er '.sessions[0].sourcePath' <<<"$output")"; then
    printf '[FAIL] %s did not emit sourcePath: %s\n' "$label" "$output"
    FAILURES=$((FAILURES + 1))
  elif [[ "$actual" != "$expected" ]]; then
    printf '[FAIL] %s sourcePath mismatch\n' "$label"
    printf '  expected: %s\n' "$expected"
    printf '  actual:   %s\n' "$actual"
    FAILURES=$((FAILURES + 1))
  elif [[ ! -f "$actual" ]]; then
    printf '[FAIL] %s sourcePath does not exist: %s\n' "$label" "$actual"
    FAILURES=$((FAILURES + 1))
  else
    printf '[PASS] %s emits its indexable source path\n' "$label"
  fi
}

assert_session_ids() {
  local label="$1"
  local expected="$2"
  shift 2

  local output actual
  if ! output="$("$@")"; then
    printf '[FAIL] %s enumerator exited unsuccessfully\n' "$label"
    FAILURES=$((FAILURES + 1))
    return
  fi

  if ! actual="$(jq -cer '[.sessions[].id]' <<<"$output")"; then
    printf '[FAIL] %s emitted invalid session JSON: %s\n' "$label" "$output"
    FAILURES=$((FAILURES + 1))
  elif [[ "$actual" != "$expected" ]]; then
    printf '[FAIL] %s session ids mismatch\n' "$label"
    printf '  expected: %s\n' "$expected"
    printf '  actual:   %s\n' "$actual"
    FAILURES=$((FAILURES + 1))
  else
    printf '[PASS] %s emits only directly resumable sessions\n' "$label"
  fi
}

CLAUDE_PROJECT="-${WORKSPACE#/}"
CLAUDE_PROJECT="${CLAUDE_PROJECT//\//-}"
CLAUDE_PROJECT="${CLAUDE_PROJECT//./-}"
CLAUDE_SOURCE="${FIXTURE_HOME}/.claude/projects/${CLAUDE_PROJECT}/claude-session.jsonl"
mkdir -p "$(dirname "$CLAUDE_SOURCE")"
printf '{"type":"user","sessionId":"claude-session","cwd":"%s","message":{"content":"hello"}}\n' \
  "$WORKSPACE" >"$CLAUDE_SOURCE"
assert_source_path \
  "claude-code" \
  "$CLAUDE_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/claude-code/list_recent_sessions.sh" "$WORKSPACE"

# The cwds below are never created; the enumerator only encodes them. Each
# expected folder name is Claude Code 2.1.289's own encoding, computed by
# running the functions copied verbatim from its binary under node:
#   node -e 'var zie=200;function Le(e){return Math.abs(jee(e)).toString(36)}
#     function k(e){return e.replace(/[^a-zA-Z0-9]/g,"-")}
#     function mP(e){let n=k(e);if(n.length<=zie)return n;return`${n.slice(0,zie)}-${Le(e)}`}
#     function jee(t){let e=0;for(let n=0;n<t.length;n++)e=(e<<5)-e+t.charCodeAt(n)|0;return e}
#     console.log(mP(process.argv[1]))' "<cwd>"
claude_transcript() {
  local folder="$1" session="$2" cwd="$3" entrypoint="${4:-cli}"
  local source="${FIXTURE_HOME}/.claude/projects/${folder}/${session}.jsonl"
  mkdir -p "$(dirname "$source")"
  printf '{"type":"user","message":{"role":"user","content":"hello"},"entrypoint":"%s","cwd":"%s","sessionId":"%s"}\n' \
    "$entrypoint" "$cwd" "$session" >"$source"
  printf '%s' "$source"
}

assert_claude_cwd() {
  local label="$1" folder="$2" session="$3" cwd="$4"
  assert_source_path \
    "$label" \
    "$(claude_transcript "$folder" "$session" "$cwd")" \
    env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/claude-code/list_recent_sessions.sh" "$cwd"
}

assert_claude_cwd \
  "claude-code cwd with '_' and '@'" \
  "-Users-fixture-dev-my-project-v2" \
  claude-symbols \
  "/Users/fixture/dev/my_project@v2"

assert_claude_cwd \
  "claude-code cwd with non-ASCII BMP char" \
  "-Users-fixture-dev-caf-" \
  claude-bmp \
  "/Users/fixture/dev/café"

CLAUDE_EXACT_LIMIT_CWD="/$(printf 'x%.0s' $(seq 1 199))"
assert_claude_cwd \
  "claude-code cwd encoding to exactly 200 chars (no hash suffix)" \
  "-${CLAUDE_EXACT_LIMIT_CWD#/}" \
  claude-exact-limit \
  "$CLAUDE_EXACT_LIMIT_CWD"

# 214 encoded chars → truncated to 200 + '-' + base36 hash. The emoji is two
# UTF-16 units (two '-'), and jee() is negative here (-1359635390), so the
# abs() step is exercised too.
assert_claude_cwd \
  "claude-code cwd encoding past 200 chars (hash suffix)" \
  "-Users-fixture-dev----launch-caf--workspace-a-deliberately-long-directory-name-to-push-the-encoded-project-folder-past-claude-codes-two-hundred-character-limit-and-then-some-more-nesting-so-the-hash-s-mhhpdq" \
  claude-long \
  "/Users/fixture/dev/🚀 launch/café-workspace/a-deliberately-long-directory-name-to-push-the-encoded-project-folder-past-claude-codes-two-hundred-character-limit/and-then-some-more-nesting-so-the-hash-suffix-kicks-in"

# atrium's own chat panes write "entrypoint":"sdk-*" transcripts (issue #124).
# Claude Code's /resume picker hides SDK entrypoints; atrium's launcher must not.
CLAUDE_SDK_CWD="/Users/fixture/dev/sdk-entrypoints"
CLAUDE_SDK_CLI="$(claude_transcript -Users-fixture-dev-sdk-entrypoints sdk-cli-session "$CLAUDE_SDK_CWD" sdk-cli)"
CLAUDE_SDK_TS="$(claude_transcript -Users-fixture-dev-sdk-entrypoints sdk-ts-session "$CLAUDE_SDK_CWD" sdk-ts)"
touch -t 202607210000 "$CLAUDE_SDK_CLI"
touch -t 202607220000 "$CLAUDE_SDK_TS"
assert_session_ids \
  "claude-code sdk-cli and sdk-ts entrypoints" \
  '["sdk-ts-session","sdk-cli-session"]' \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/claude-code/list_recent_sessions.sh" "$CLAUDE_SDK_CWD"

CODEX_SOURCE="${FIXTURE_HOME}/.codex/sessions/2026/07/21/rollout-fixture.jsonl"
mkdir -p "$(dirname "$CODEX_SOURCE")"
printf '{"type":"session_meta","timestamp":"2026-07-21T12:00:00Z","payload":{"id":"codex-session","cwd":"%s","timestamp":"2026-07-21T12:00:00Z"}}\n' \
  "$WORKSPACE" >"$CODEX_SOURCE"
assert_source_path \
  "codex rollout" \
  "$CODEX_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"

CODEX_CREATED_LATER="${FIXTURE_HOME}/.codex/sessions/2026/07/22/rollout-created-later.jsonl"
CODEX_CHILD="${FIXTURE_HOME}/.codex/sessions/2026/07/24/rollout-child.jsonl"
CODEX_NESTED_CHILD="${FIXTURE_HOME}/.codex/sessions/2026/07/24/rollout-nested-child.jsonl"
mkdir -p "$(dirname "$CODEX_CREATED_LATER")" "$(dirname "$CODEX_CHILD")"
printf '{"type":"session_meta","timestamp":"2026-07-22T12:00:00Z","payload":{"id":"codex-created-later","cwd":"%s","timestamp":"2026-07-22T12:00:00Z"}}\n' \
  "$WORKSPACE" >"$CODEX_CREATED_LATER"
printf '{"type":"session_meta","timestamp":"2026-07-24T12:00:00Z","payload":{"id":"codex-child","cwd":"%s","timestamp":"2026-07-24T12:00:00Z","forked_from_id":"codex-session","parent_thread_id":"codex-session","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"codex-session"}}}}}\n' \
  "$WORKSPACE" >"$CODEX_CHILD"
printf '{"type":"session_meta","timestamp":"2026-07-24T13:00:00Z","payload":{"id":"codex-nested-child","cwd":"%s","source":{"subagent":{}}}}\n' \
  "$WORKSPACE" >"$CODEX_NESTED_CHILD"
touch -t 202607230000 "$CODEX_SOURCE"
touch -t 202607220000 "$CODEX_CREATED_LATER"
touch -t 202607240000 "$CODEX_CHILD"
touch -t 202607240100 "$CODEX_NESTED_CHILD"
assert_session_ids \
  "codex rollout top-level filter and activity ordering" \
  '["codex-session","codex-created-later"]' \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"

CODEX_DB_HOME="${FIXTURE_HOME}/codex-db-home"
CODEX_DB="${CODEX_DB_HOME}/.codex/state_5.sqlite"
CODEX_DB_ROLLOUT="${CODEX_DB_HOME}/.codex/rollout-db-session.jsonl"
mkdir -p "$(dirname "$CODEX_DB")"
printf '{"type":"session_meta","payload":{"id":"codex-db-session","cwd":"%s"}}\n' \
  "$WORKSPACE" >"$CODEX_DB_ROLLOUT"
sqlite3 "$CODEX_DB" \
  "CREATE TABLE threads(id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, first_user_message TEXT, archived INTEGER, thread_source TEXT, rollout_path TEXT, recency_at_ms INTEGER); INSERT INTO threads VALUES('codex-db-session', '${WORKSPACE}', 'fixture', 1784635200, '', 0, 'user', '${CODEX_DB_ROLLOUT}', 1784635200000); INSERT INTO threads VALUES('codex-db-child', '${WORKSPACE}', 'child fixture', 1784635300, '', 0, 'subagent', '${CODEX_DB_ROLLOUT}', 1784635300000);"
assert_source_path \
  "codex sqlite" \
  "$CODEX_DB_ROLLOUT" \
  env HOME="$CODEX_DB_HOME" bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"
assert_session_ids \
  "codex sqlite top-level filter" \
  '["codex-db-session"]' \
  env HOME="$CODEX_DB_HOME" bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"

NO_JQ_BIN="${FIXTURE_HOME}/no-jq-bin"
mkdir -p "$NO_JQ_BIN"
for dependency in bash perl sqlite3; do
  ln -s "$(command -v "$dependency")" "$NO_JQ_BIN/$dependency"
done
assert_source_path \
  "codex sqlite without jq" \
  "$CODEX_DB" \
  env HOME="$CODEX_DB_HOME" PATH="$NO_JQ_BIN" \
  bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"
assert_session_ids \
  "codex sqlite top-level filter without jq" \
  '["codex-db-session"]' \
  env HOME="$CODEX_DB_HOME" PATH="$NO_JQ_BIN" \
  bash "$ROOT/adapters/codex/list_recent_sessions.sh" "$WORKSPACE"

ANTIGRAVITY_ROOT="${FIXTURE_HOME}/.gemini/antigravity-cli"
ANTIGRAVITY_SOURCE="${ANTIGRAVITY_ROOT}/brain/agy-session/.system_generated/logs/transcript.jsonl"
mkdir -p "$(dirname "$ANTIGRAVITY_SOURCE")" "${ANTIGRAVITY_ROOT}/cache" "${ANTIGRAVITY_ROOT}/conversations"
jq -nc --arg cwd "$WORKSPACE" '{($cwd): "agy-session"}' \
  >"${ANTIGRAVITY_ROOT}/cache/last_conversations.json"
printf 'fixture' >"${ANTIGRAVITY_ROOT}/conversations/agy-session.pb"
printf '{"type":"USER_INPUT","content":"<USER_REQUEST>Hello</USER_REQUEST>"}\n' \
  >"$ANTIGRAVITY_SOURCE"
assert_source_path \
  "antigravity" \
  "$ANTIGRAVITY_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/antigravity/list_recent_sessions.sh" "$WORKSPACE"

CURSOR_HASH="$(python3 -c 'import hashlib, os, sys; print(hashlib.md5(os.path.realpath(sys.argv[1]).encode()).hexdigest())' "$WORKSPACE")"
CURSOR_SOURCE="${FIXTURE_HOME}/.cursor/chats/${CURSOR_HASH}/cursor-session/store.db"
mkdir -p "$(dirname "$CURSOR_SOURCE")"
sqlite3 "$CURSOR_SOURCE" 'CREATE TABLE meta(key TEXT, value TEXT);'
assert_source_path \
  "cursor-agent" \
  "$CURSOR_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/cursor-agent/list_recent_sessions.sh" "$WORKSPACE"

OPENCODE_PROJECT="${FIXTURE_HOME}/.local/share/opencode/project/project-fixture"
OPENCODE_SOURCE="${OPENCODE_PROJECT}/storage/session/info/opencode-session.json"
mkdir -p "$(dirname "$OPENCODE_SOURCE")"
jq -nc --arg path "$WORKSPACE" '{path: $path}' >"${OPENCODE_PROJECT}/project.json"
printf '{"id":"opencode-session","title":"fixture","time":{"updated":1784635200000}}\n' \
  >"$OPENCODE_SOURCE"
assert_source_path \
  "opencode" \
  "$OPENCODE_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/opencode/list_recent_sessions.sh" "$WORKSPACE"

OPENCODE_CHILD="${OPENCODE_PROJECT}/storage/session/info/opencode-child.json"
printf '{"id":"opencode-child","parentID":"opencode-session","title":"child fixture","time":{"updated":1784635300000}}\n' \
  >"$OPENCODE_CHILD"
assert_session_ids \
  "opencode top-level filter" \
  '["opencode-session"]' \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/opencode/list_recent_sessions.sh" "$WORKSPACE"

OPENCODE2_DB="${FIXTURE_HOME}/.local/share/opencode/opencode.db"
mkdir -p "$(dirname "$OPENCODE2_DB")"
sqlite3 "$OPENCODE2_DB" \
  "CREATE TABLE session_v2(id TEXT PRIMARY KEY, directory TEXT NOT NULL, parent_id TEXT, title TEXT, time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, time_archived INTEGER); INSERT INTO session_v2 VALUES('opencode2-session', '${WORKSPACE}', NULL, 'fixture v2', 1784635100000, 1784635200000, NULL); INSERT INTO session_v2 VALUES('opencode2-child', '${WORKSPACE}', 'opencode2-session', 'child v2', 1784635250000, 1784635300000, NULL);"
assert_source_path \
  "opencode2" \
  "$OPENCODE2_DB" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/opencode2/list_recent_sessions.sh" "$WORKSPACE"
assert_session_ids \
  "opencode2 top-level filter" \
  '["opencode2-session"]' \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/opencode2/list_recent_sessions.sh" "$WORKSPACE"

PI_DIR="${FIXTURE_HOME}/pi-sessions"
PI_SOURCE="${PI_DIR}/pi-session.jsonl"
mkdir -p "$PI_DIR"
printf '{"id":"pi-session","cwd":"%s"}\n{"role":"user","content":"hello"}\n' \
  "$WORKSPACE" >"$PI_SOURCE"
assert_source_path \
  "pi" \
  "$PI_SOURCE" \
  env HOME="$FIXTURE_HOME" PI_CODING_AGENT_SESSION_DIR="$PI_DIR" \
  bash "$ROOT/adapters/pi/list_recent_sessions.sh" "$WORKSPACE"

GROK_ENCODED="$(printf '%s' "$WORKSPACE" | perl -MURI::Escape -e 'print uri_escape(<STDIN>, "^A-Za-z0-9");')"
GROK_SESSION="${FIXTURE_HOME}/.grok/sessions/${GROK_ENCODED}/grok-session"
GROK_SOURCE="${GROK_SESSION}/chat_history.jsonl"
mkdir -p "$GROK_SESSION"
printf '{"id":"grok-session","cwd":"%s","generated_title":"fixture","updated_at":"2026-07-21T12:00:00Z"}\n' \
  "$WORKSPACE" >"${GROK_SESSION}/summary.json"
printf '{"role":"user","content":"hello"}\n' >"$GROK_SOURCE"
assert_source_path \
  "grok" \
  "$GROK_SOURCE" \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/grok/list_recent_sessions.sh" "$WORKSPACE"

for i in $(seq 1 20); do
  GROK_CHILD_SESSION="${FIXTURE_HOME}/.grok/sessions/${GROK_ENCODED}/grok-child-${i}"
  mkdir -p "$GROK_CHILD_SESSION"
  if [[ "$i" -eq 20 ]]; then
    printf '{"id":"grok-child-%s","cwd":"%s","generated_title":"child fixture","updated_at":"2026-07-22T12:00:00Z","session_kind":"subagent_resume","parent_session_id":"grok-session"}\n' \
      "$i" "$WORKSPACE" >"${GROK_CHILD_SESSION}/summary.json"
  else
    printf '{"id":"grok-child-%s","cwd":"%s","generated_title":"child fixture","updated_at":"2026-07-22T12:00:00Z","session_kind":"subagent"}\n' \
      "$i" "$WORKSPACE" >"${GROK_CHILD_SESSION}/summary.json"
  fi
  touch -t "20260722$((1000 + i))" "${GROK_CHILD_SESSION}/summary.json"
done
touch -t 202607210000 "${GROK_SESSION}/summary.json"
assert_session_ids \
  "grok top-level filter before limit" \
  '["grok-session"]' \
  env HOME="$FIXTURE_HOME" bash "$ROOT/adapters/grok/list_recent_sessions.sh" "$WORKSPACE"

HERMES_HOME_DIR="${FIXTURE_HOME}/hermes-home"
HERMES_SOURCE="${HERMES_HOME_DIR}/state.db"
mkdir -p "$HERMES_HOME_DIR"
sqlite3 "$HERMES_SOURCE" \
  "CREATE TABLE sessions(id TEXT, title TEXT, cwd TEXT, ended_at INTEGER, started_at INTEGER, source TEXT, archived INTEGER); INSERT INTO sessions VALUES('hermes-session', 'fixture', '${WORKSPACE}', 1784635200, 1784635100, 'cli', 0);"
assert_source_path \
  "hermes" \
  "$HERMES_SOURCE" \
  env HOME="$FIXTURE_HOME" HERMES_HOME="$HERMES_HOME_DIR" \
  bash "$ROOT/adapters/hermes/list_recent_sessions.sh" "$WORKSPACE"

OMP_DIR="${FIXTURE_HOME}/omp-sessions"
OMP_SOURCE="${OMP_DIR}/omp-session.jsonl"
mkdir -p "$OMP_DIR"
printf '{"type":"title","title":"fixture"}\n{"type":"session","id":"omp-session","cwd":"%s"}\n' \
  "$WORKSPACE" >"$OMP_SOURCE"
assert_source_path \
  "omp" \
  "$OMP_SOURCE" \
  env HOME="$FIXTURE_HOME" OMP_CODING_AGENT_SESSION_DIR="$OMP_DIR" \
  bash "$ROOT/adapters/omp/list_recent_sessions.sh" "$WORKSPACE"

if ! jq -e '
  .properties.sessions.items.properties
  | has("sourcePath") and has("sourceMtimeNanos") and has("sourceSize")
' "$ROOT/schemas/methods/list_recent_sessions.schema.json" >/dev/null; then
  printf '[FAIL] list_recent_sessions schema does not expose freshness metadata\n'
  FAILURES=$((FAILURES + 1))
else
  printf '[PASS] list_recent_sessions schema exposes freshness metadata\n'
fi

for adapter in claude-code codex antigravity cursor-agent opencode opencode2 pi grok hermes omp muse; do
  manifest_version="$(jq -r '.version' "$ROOT/adapters/$adapter/adapter.json")"
  registry_version="$(jq -r --arg adapter "$adapter" '.adapters[] | select(.name == $adapter) | .version' "$ROOT/registry.json")"
  if [[ "$manifest_version" != "$registry_version" ]]; then
    printf '[FAIL] %s manifest/registry version mismatch (%s != %s)\n' \
      "$adapter" "$manifest_version" "$registry_version"
    FAILURES=$((FAILURES + 1))
  fi
done

if [[ "$FAILURES" -gt 0 ]]; then
  exit 1
fi
