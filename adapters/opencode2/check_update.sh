#!/usr/bin/env bash
set -euo pipefail

# <data>/adapters/<name> is a symlink into .managed/<name>/generations/<id>
# and `..` through it resolves physically, so find shared/ from the logical path.
SCRIPT_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$SCRIPT_DIR" in
  */.managed/*/generations/*) SHARED_DIR="${SCRIPT_DIR%/.managed/*}/shared" ;;
  *) SHARED_DIR="${SCRIPT_DIR%/*}/shared" ;;
esac
source "$SHARED_DIR/package-manager.sh"

json_error() {
  local message="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -nc --arg error "$message" '{updateAvailable: false, error: $error}'
  else
    message="$(printf '%s' "$message" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    printf '{"updateAvailable":false,"error":"%s"}\n' "$message"
  fi
  exit 0
}

extract_version() {
  printf '%s\n' "$1" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?' | sed -n '1p'
}

version_is_newer() {
  local installed_core="${1%%[-+]*}"
  local latest_core="${2%%[-+]*}"
  awk -v installed="$installed_core" -v latest="$latest_core" 'BEGIN {
    split(installed, i, "."); split(latest, l, ".")
    for (n = 1; n <= 3; n++) {
      if ((l[n] + 0) > (i[n] + 0)) exit 0
      if ((l[n] + 0) < (i[n] + 0)) exit 1
    }
    exit 1
  }'
}

command -v jq >/dev/null 2>&1 || json_error "jq not found"
# A copy the maker's installer added after atrium started is not on PATH yet.
PATH="$PATH:$HOME/.opencode/bin"
OPENCODE_BIN="$(command -v opencode2 2>/dev/null || true)"
[[ -n "$OPENCODE_BIN" ]] || json_error "opencode2 not found"

# If `opencode2` is an atrium wrapper script or shim symlink pointing to
# `opencode` (Homebrew Core / mise 2.x installs ship only `bin/opencode`),
# resolve package-manager ownership against the target `opencode` binary.
PM_BIN="$OPENCODE_BIN"
PM_NAME="opencode2"
if [[ -f "$OPENCODE_BIN" && ! -L "$OPENCODE_BIN" ]] \
  && [[ "$(sed -n '2p' "$OPENCODE_BIN" 2>/dev/null)" == "# atrium-opencode2-shim" ]]; then
  shim_target="$(sed -n 's/^# target=//p' "$OPENCODE_BIN" | head -n 1)"
  if [[ -n "$shim_target" ]]; then
    case "${shim_target##*/}" in
      opencode) PM_BIN="$shim_target"; PM_NAME="opencode" ;;
      opencode2) PM_BIN="$shim_target"; PM_NAME="opencode2" ;;
    esac
  fi
elif [[ -L "$OPENCODE_BIN" ]]; then
  shim_target="$(readlink "$OPENCODE_BIN" 2>/dev/null || true)"
  [[ "$shim_target" == /* ]] || shim_target="$(dirname "$OPENCODE_BIN")/$shim_target"
  if [[ "${shim_target##*/}" == "opencode" ]]; then
    PM_BIN="$shim_target"
    PM_NAME="opencode"
  fi
fi

mise_tool=""
if mise_tool="$(atrium_mise_tool_for_binary "$PM_BIN" "$PM_NAME")" \
  && mise_bin="$(atrium_mise_command "$PM_BIN")" \
  && mise_current="$(atrium_mise_current_binary "$PM_BIN" "$mise_bin" "$PM_NAME")"; then
  mise_owner="$PM_BIN"
  OPENCODE_BIN="$mise_current"
else
  mise_tool=""
fi

installed_output="$(OPENCODE_DISABLE_AUTOUPDATE=1 "$OPENCODE_BIN" --version 2>&1)" || json_error "failed to determine installed OpenCode 2 version"
installed_version="$(extract_version "$installed_output")" || true
[[ -n "$installed_version" ]] || json_error "failed to parse installed OpenCode 2 version"

if [[ -n "$mise_tool" ]]; then
  # mise holds back releases younger than the user's minimum_release_age.
  published_version="$(atrium_mise_latest_version "$mise_owner" "$mise_bin" "$mise_tool")" || json_error "failed to fetch latest mise OpenCode 2 version"
  latest_version="$(extract_version "$published_version")" || true
elif atrium_binary_is_homebrew_managed "$PM_BIN"; then
  # Homebrew can only move to the version its tap publishes, which can lag npm.
  if brew_package="$(atrium_official_homebrew_package "$PM_BIN")"; then
    command -v curl >/dev/null 2>&1 || json_error "curl not found"
    published_version="$(atrium_homebrew_published_version "$brew_package")" || json_error "failed to fetch latest Homebrew OpenCode 2 version"
    latest_version="$(extract_version "$published_version")" || true
  else
    latest_version="$installed_version"
  fi
else
  command -v curl >/dev/null 2>&1 || json_error "curl not found"
  registry_json="$(curl -fsS --connect-timeout 2 --max-time 5 'https://registry.npmjs.org/-/package/@opencode/cli/dist-tags' 2>/dev/null)" || json_error "failed to fetch latest OpenCode 2 version"
  latest_version="$(printf '%s' "$registry_json" | jq -er '.latest | select(type == "string" and length > 0)' 2>/dev/null)" || json_error "failed to parse latest OpenCode 2 version"
fi
[[ "$latest_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]] || json_error "failed to parse latest OpenCode 2 version"

update_available=false
if version_is_newer "$installed_version" "$latest_version"; then
  update_available=true
fi

jq -nc --arg installed "$installed_version" --arg latest "$latest_version" --argjson available "$update_available" \
  '{installedVersion: $installed, latestVersion: $latest, updateAvailable: $available}'
