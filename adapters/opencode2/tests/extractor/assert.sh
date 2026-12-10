#!/usr/bin/env bash
set -euo pipefail

# assert.sh — Smoke-test opencode2's SQLite extract_session.sh and
# list_recent_sessions.sh against a synthetic OpenCode 2.5.1 SQLite fixture.

ADAPTER_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURE_DIR="$(cd "$(dirname "$0")" && pwd)"
SESSION_ID="$(tr -d '[:space:]' < "$FIXTURE_DIR/fixture-session-id.txt")"
SCHEMAS_DIR="$(cd "$ADAPTER_DIR/../../schemas" && pwd)"

if ! command -v python3 >/dev/null 2>&1; then
  echo "[SKIP] python3 not available; cannot run extractor fixture test" >&2
  exit 0
fi

# Verify Python companion uses stdlib only (IB.5)
if [[ -f "$ADAPTER_DIR/extract_session.py" ]]; then
  THIRD_PARTY=$(grep -E "^(from|import) " "$ADAPTER_DIR/extract_session.py" \
    | grep -vE "^(from|import) (argparse|json|os|pathlib|re|sqlite3|sys|datetime|__future__|hashlib|time)\b" || true)
  if [[ -n "$THIRD_PARTY" ]]; then
    echo "[FAIL] extract_session.py uses third-party imports:" >&2
    echo "$THIRD_PARTY" >&2
    exit 1
  fi
fi

# Verify shebang + setopt (IB.8)
if ! head -1 "$ADAPTER_DIR/extract_session.sh" | grep -q "^#!/usr/bin/env bash$"; then
  echo "[FAIL] missing or wrong shebang in extract_session.sh" >&2
  exit 1
fi
if ! head -3 "$ADAPTER_DIR/extract_session.sh" | grep -q "^set -euo pipefail$"; then
  echo "[FAIL] missing 'set -euo pipefail' in extract_session.sh" >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d /tmp/atrium-opencode2-extractor.XXXXXX)"
trap 'rm -rf "${TMP_ROOT:?}"' EXIT

DB_PATH="$TMP_ROOT/opencode.db"
python3 - "$FIXTURE_DIR/fixture.sql" "$DB_PATH" <<'PY'
import sqlite3, sys
conn = sqlite3.connect(sys.argv[2])
conn.executescript(open(sys.argv[1], encoding="utf-8").read())
conn.commit()
conn.close()
PY

# Exit-code contract: source-not-found returns 1 (IB.6)
set +e
ATRIUM_TEST_TRANSCRIPT_ROOT="$TMP_ROOT" \
  "$ADAPTER_DIR/extract_session.sh" \
    --session-id "nonexistent-session-xyz" \
    --cwd /work/proj \
    --depth quick \
  >/dev/null 2>&1
EXIT_NOT_FOUND=$?
set -e
if [[ "$EXIT_NOT_FOUND" -ne 1 ]]; then
  echo "[FAIL] expected exit 1 for missing session, got $EXIT_NOT_FOUND" >&2
  exit 1
fi
echo "[PASS] exit code 1 on source-not-found"

run_depth() {
  local depth="$1" expected_min="$2"
  local tmp
  tmp="$(mktemp)"

  ATRIUM_TEST_TRANSCRIPT_ROOT="$TMP_ROOT" \
    "$ADAPTER_DIR/extract_session.sh" \
      --session-id "$SESSION_ID" \
      --cwd /work/proj \
      --depth "$depth" \
    > "$tmp"

  local line_count
  line_count="$(wc -l < "$tmp" | tr -d ' ')"
  if [[ "$line_count" -lt "$expected_min" ]]; then
    echo "[FAIL] depth=$depth emitted $line_count lines, expected >= $expected_min" >&2
    cat "$tmp" >&2
    rm -f "$tmp"
    return 1
  fi

  # The heredoc is python's stdin (the program), so the events go by path.
  python3 - "$SCHEMAS_DIR/canonical-event.schema.json" "$depth" "$tmp" <<'PY' || { rm -f "$tmp"; return 1; }
import json, sys
try:
    import jsonschema
except ImportError:
    print("[SKIP] jsonschema not available; line-level validation skipped", file=sys.stderr)
    sys.exit(0)
schema = json.load(open(sys.argv[1]))
depth = sys.argv[2]
validator = jsonschema.Draft202012Validator(schema)
errors = []
events = []
for i, line in enumerate(open(sys.argv[3], encoding="utf-8")):
    line = line.strip()
    if not line:
        continue
    event = json.loads(line)
    events.append(event)
    for err in validator.iter_errors(event):
        errors.append(f"line {i+1}: {err.message}")
if errors:
    for e in errors:
        print(f"[FAIL] {e}", file=sys.stderr)
    sys.exit(1)
assert events[0]["adapter"] == "opencode2", events[0]
if depth == "deep":
    results = [e for e in events if e["type"] == "tool_result"]
    assert len(results) == 1 and results[0]["text"] == "3 passed", results
PY
  echo "[PASS] depth=$depth ($line_count lines)"
  rm -f "$tmp"
}

run_depth quick 2
run_depth standard 6
run_depth deep 7

# Verify list_recent_sessions.sh against the SQLite DB (filters child + archived + other cwd)
listed="$(env OPENCODE_DB="$DB_PATH" bash "$ADAPTER_DIR/list_recent_sessions.sh" "/work/proj")"
ids="$(printf '%s' "$listed" | jq -cer '[.sessions[].id]')"
if [[ "$ids" != '["ses_v2_fixture_001"]' ]]; then
  echo "[FAIL] list_recent_sessions returned unexpected ids: $ids" >&2
  exit 1
fi
src_path="$(printf '%s' "$listed" | jq -er '.sessions[0].sourcePath')"
if [[ "$src_path" != "$DB_PATH" ]]; then
  echo "[FAIL] list_recent_sessions sourcePath mismatch: $src_path != $DB_PATH" >&2
  exit 1
fi
echo "[PASS] list_recent_sessions.sh SQLite top-level + cwd + sourcePath checks passed"
echo "[PASS] opencode2 extractor fixture test complete"
