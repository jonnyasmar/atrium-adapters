#!/usr/bin/env bash
# hooks.sh pane-guard for opencode2: confirms live markers under
# adapter-state/opencode2/loaded/<pane>.json.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/atrium-pane-guard2.XXXXXX)"
trap 'rm -rf "${TMP:?}"' EXIT
dir="$TMP/adapter-state/opencode2/loaded"
mkdir -p "$dir"
printf '{"paneId":"live","api":"v2","opencodeVersion":"2.5.1","pid":%s}\n' "$$" >"$dir/live.json"
printf '{"paneId":"dead","api":"v2","opencodeVersion":"2.5.1","pid":999999}\n' >"$dir/dead.json"
printf '{"paneId":"deg","api":"v2","opencodeVersion":"2.5.1","pid":%s,"guard":"degraded","guardReason":"the command guard failed open at least once: no answer","guardFirstFailedAt":"2026-12-09T00:00:00.000Z"}\n' "$$" >"$dir/deg.json"

failures=0
expect() {
  local got
  got="$(ATRIUM_DATA_DIR="$TMP" bash "$HERE/../../hooks.sh" pane-guard "$1" | jq -c '[.guard, .api, .opencodeVersion]')"
  if [ "$got" = "$2" ]; then echo "ok  - $3"; else echo "FAIL - $3: expected $2, got $got"; failures=$((failures + 1)); fi
}
expect live '["confirmed","v2","2.5.1"]' "live marker confirms opencode2 pane"
expect dead '["unconfirmed",null,null]' "dead pid marker is unconfirmed"
expect none '["unconfirmed",null,null]' "missing marker is unconfirmed"
expect deg '["degraded","v2","2.5.1"]' "degraded guard marker reports degraded"
[ "$failures" -eq 0 ]
