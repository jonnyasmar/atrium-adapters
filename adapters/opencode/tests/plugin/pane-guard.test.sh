#!/usr/bin/env bash
# hooks.sh pane-guard: a pane is `confirmed` only while the process that wrote
# its loaded marker is alive; no marker, or a dead one, is `unconfirmed`.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/atrium-pane-guard.XXXXXX)"
trap 'rm -rf "${TMP:?}"' EXIT
dir="$TMP/adapter-state/opencode/loaded"
mkdir -p "$dir"
printf '{"paneId":"live","api":"v2","opencodeVersion":"2.4.3","pid":%s}\n' "$$" >"$dir/live.json"
printf '{"paneId":"dead","api":"v1","opencodeVersion":null,"pid":999999}\n' >"$dir/dead.json"

printf '{"paneId":"deg","api":"v2","opencodeVersion":"2.4.3","pid":%s,"guard":"degraded","guardReason":"the command guard failed open at least once: no answer","guardFirstFailedAt":"2026-12-01T00:00:00.000Z"}\n' "$$" >"$dir/deg.json"
printf '{}' >"$dir/stale.json"
touch -t 202001010000 "$dir/stale.json"

failures=0
expect() {
  local got
  got="$(ATRIUM_DATA_DIR="$TMP" bash "$HERE/../../hooks.sh" pane-guard "$1" | jq -c '[.guard, .api, .opencodeVersion]')"
  if [ "$got" = "$2" ]; then echo "ok  - $3"; else echo "FAIL - $3: expected $2, got $got"; failures=$((failures + 1)); fi
}
expect live '["confirmed","v2","2.4.3"]' "a live marker confirms the pane and reports the API and version"
expect dead '["unconfirmed",null,null]' "a marker whose process is gone does not confirm"
expect none '["unconfirmed",null,null]' "no marker is unconfirmed"
expect deg '["degraded","v2","2.4.3"]' "a guard that failed open reads degraded"
got="$(ATRIUM_DATA_DIR="$TMP" bash "$HERE/../../hooks.sh" pane-guard deg | jq -c '[.reason, .firstFailedAt]')"
if [ "$got" = '["the command guard failed open at least once: no answer","2026-12-01T00:00:00.000Z"]' ]; then
  echo "ok  - degraded carries the reason and the first failure's time"
else
  echo "FAIL - degraded reason: $got"; failures=$((failures + 1))
fi
if [ -f "$dir/stale.json" ]; then echo "ok  - pane-guard does not walk or prune the folder"; else echo "FAIL - pane-guard pruned"; failures=$((failures + 1)); fi
[ "$failures" -eq 0 ]
