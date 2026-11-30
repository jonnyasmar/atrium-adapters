#!/usr/bin/env bash
set -euo pipefail

# check_update.sh — Report whether a newer Devin CLI release exists.
# Output: {installedVersion, latestVersion, updateAvailable} per
# schemas/methods/check_update.schema.json

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$SCRIPT_DIR" in
  */.managed/*/generations/*) SHARED_DIR="${SCRIPT_DIR%/.managed/*}/shared" ;;
  *) SHARED_DIR="${SCRIPT_DIR%/*}/shared" ;;
esac
# shellcheck source=../shared/package-manager.sh
source "$SHARED_DIR/package-manager.sh"

json_error() {
  jq -nc --arg msg "$1" '{updateAvailable: false, error: $msg}'
  exit 0
}

command -v jq >/dev/null 2>&1 || {
  printf '{"updateAvailable":false,"error":"jq not found"}\n'
  exit 0
}

DEVIN_BIN="$(command -v devin 2>/dev/null || true)"
[ -n "$DEVIN_BIN" ] || json_error "devin not found"

# `devin --version` → "devin 3000.15.14 (cfa79668e1a5)"
installed_version="$("$DEVIN_BIN" --version 2>/dev/null | head -n 1 | awk '{print $2}')"
installed_version="${installed_version#v}"
[[ -n "$installed_version" ]] || json_error "failed to parse installed devin version"

if atrium_binary_is_homebrew_managed "$DEVIN_BIN"; then
  jq -nc --arg installed "$installed_version" \
    '{installedVersion: $installed, latestVersion: $installed, updateAvailable: false}'
  exit 0
fi

command -v curl >/dev/null 2>&1 || json_error "curl not found"

manifest="$(curl -fsS --connect-timeout 2 --max-time 5 \
  'https://static.devin.ai/cli/current/manifest.json' 2>/dev/null)" \
  || json_error "failed to fetch latest devin version"

latest_version="$(printf '%s' "$manifest" | jq -er '.version | select(type == "string" and length > 0)' 2>/dev/null)" \
  || json_error "failed to parse latest devin version"
latest_version="${latest_version#v}"

update_available=false
if [ "$installed_version" != "$latest_version" ]; then
  # Devin versions are calendar-ish (3000.15.14); string inequality is enough
  # when the CDN current/ pointer moves.
  update_available=true
fi

jq -nc \
  --arg installed "$installed_version" \
  --arg latest "$latest_version" \
  --argjson available "$update_available" \
  '{installedVersion: $installed, latestVersion: $latest, updateAvailable: $available}'
