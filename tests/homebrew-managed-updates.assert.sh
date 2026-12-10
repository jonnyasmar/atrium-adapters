#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

SYSTEM_PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

fail() {
  echo "[FAIL] $1" >&2
  [ -z "${2:-}" ] || echo "$2" >&2
  exit 1
}

make_stubs() {
  local bin_dir="$1"
  mkdir -p "$bin_dir"
  cat >"$bin_dir/curl" <<'EOF'
#!/usr/bin/env bash
url="${*: -1}"
echo "$url" >>"${CURL_LOG:?}"
[ "${MOCK_CURL_FAIL:-0}" = "1" ] && exit 22
case "$url" in
  https://formulae.brew.sh/api/cask/*) printf '{"version":"%s"}\n' "${MOCK_BREW_VERSION:?}" ;;
  https://formulae.brew.sh/api/formula/*) printf '{"versions":{"stable":"%s"}}\n' "${MOCK_BREW_VERSION:?}" ;;
  */manifests/*.json) printf '{"version":"%s"}\n' "${MOCK_LATEST_VERSION:?}" ;;
  *) printf '{"latest":"%s"}\n' "${MOCK_LATEST_VERSION:?}" ;;
esac
EOF
  chmod +x "$bin_dir/curl"
}

make_tool() {
  local path="$1"
  mkdir -p "$(dirname "$path")"
  cat >"$path" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] || exit 1
printf '%s\n' "${MOCK_INSTALLED_VERSION:?}"
EOF
  chmod +x "$path"
}

make_managed_adapter_layout() {
  local adapters_dir="$TMP/managed/adapters"
  local artifact generation_dir

  mkdir -p "$adapters_dir"
  for artifact in antigravity claude-code codex opencode opencode2 shared; do
    generation_dir="$adapters_dir/.managed/$artifact/generations/test"
    mkdir -p "$generation_dir"
    cp -R "$REPO_ROOT/adapters/$artifact/." "$generation_dir/"
    ln -s ".managed/$artifact/generations/test" "$adapters_dir/$artifact"
  done

  printf '%s\n' "$adapters_dir"
}

MANAGED_ADAPTERS_DIR="$(make_managed_adapter_layout)"

assert_result() {
  local name="$1" output="$2" expected_latest="$3" expected_available="$4"
  printf '%s' "$output" | jq empty >/dev/null 2>&1 || fail "$name returned invalid JSON" "$output"
  [ "$(printf '%s' "$output" | jq -r '.installedVersion')" = "2.1.231" ] \
    || fail "$name reported the wrong installed version" "$output"
  [ "$(printf '%s' "$output" | jq -r '.latestVersion')" = "$expected_latest" ] \
    || fail "$name reported the wrong latest version" "$output"
  [ "$(printf '%s' "$output" | jq -r '.updateAvailable')" = "$expected_available" ] \
    || fail "$name reported the wrong availability" "$output"
}

# Lays out <brew_root>/{bin,Caskroom|Cellar} the way Homebrew links a binary,
# with an install receipt naming the tap the package came from.
make_brew_install() {
  local brew_root="$1" binary="$2" package_dir="$3" tap="$4"
  local receipt

  make_stubs "$brew_root/bin"
  make_tool "$brew_root/$package_dir/2.1.231/$binary"
  ln -s "../$package_dir/2.1.231/$binary" "$brew_root/bin/$binary"

  case "$package_dir" in
    Caskroom/*) receipt="$brew_root/$package_dir/.metadata/INSTALL_RECEIPT.json" ;;
    Cellar/*) receipt="$brew_root/$package_dir/2.1.231/INSTALL_RECEIPT.json" ;;
  esac
  mkdir -p "$(dirname "$receipt")"
  jq -n --arg tap "$tap" '{source: {tap: $tap}}' >"$receipt"
}

run_check() {
  local script="$1" bin_dir="$2" curl_log="$3" brew_version="$4"
  shift 4
  env PATH="$bin_dir:$SYSTEM_PATH" \
    CURL_LOG="$curl_log" \
    MOCK_INSTALLED_VERSION=2.1.231 \
    MOCK_LATEST_VERSION=2.1.240 \
    MOCK_BREW_VERSION="$brew_version" \
    "$@" \
    "$script"
}

check_adapter() {
  local adapter="$1" binary="$2" package_dir="$3" direct_source="$4"
  local script="$MANAGED_ADAPTERS_DIR/$adapter/check_update.sh"
  local case_dir="$TMP/${adapter}-${package_dir//\//-}"
  local api_url official_tap brew_root out

  case "$package_dir" in
    Caskroom/*)
      api_url="https://formulae.brew.sh/api/cask/${package_dir#Caskroom/}.json"
      official_tap="homebrew/cask"
      ;;
    Cellar/*)
      api_url="https://formulae.brew.sh/api/formula/${package_dir#Cellar/}.json"
      official_tap="homebrew/core"
      ;;
  esac

  # Official tap with a newer published version: compare against Homebrew
  # (2.1.235), never upstream (2.1.240) — brew can't install what it hasn't published.
  brew_root="$case_dir-brew-newer"
  make_brew_install "$brew_root" "$binary" "$package_dir" "$official_tap"
  out="$(run_check "$script" "$brew_root/bin" "$brew_root/curl.log" 2.1.235)"
  assert_result "$adapter Homebrew install behind its tap" "$out" "2.1.235" "true"
  [ "$(cat "$brew_root/curl.log")" = "$api_url" ] \
    || fail "$adapter did not query exactly $api_url" "$(cat "$brew_root/curl.log")"

  brew_root="$case_dir-brew-current"
  make_brew_install "$brew_root" "$binary" "$package_dir" "$official_tap"
  out="$(run_check "$script" "$brew_root/bin" "$brew_root/curl.log" 2.1.231)"
  assert_result "$adapter Homebrew install matching its tap" "$out" "2.1.231" "false"

  # Third-party taps aren't on formulae.brew.sh; a same-named official package
  # could report an unrelated version, so stay quiet and off the network.
  brew_root="$case_dir-brew-third-party"
  make_brew_install "$brew_root" "$binary" "$package_dir" "someone/tap"
  out="$(run_check "$script" "$brew_root/bin" "$brew_root/curl.log" 2.1.235)"
  assert_result "$adapter third-party tap install" "$out" "2.1.231" "false"
  [ ! -e "$brew_root/curl.log" ] || fail "$adapter queried the network for a third-party tap"

  brew_root="$case_dir-brew-offline"
  make_brew_install "$brew_root" "$binary" "$package_dir" "$official_tap"
  out="$(run_check "$script" "$brew_root/bin" "$brew_root/curl.log" 2.1.235 MOCK_CURL_FAIL=1)"
  [ "$(printf '%s' "$out" | jq -r '.updateAvailable')" = "false" ] \
    && [ -n "$(printf '%s' "$out" | jq -r '.error // empty')" ] \
    || fail "$adapter did not report a failed Homebrew lookup as an error" "$out"

  local direct_root="$case_dir-direct"
  make_stubs "$direct_root/bin"
  make_tool "$direct_root/lib/node_modules/$adapter/cli.js"
  ln -s "../lib/node_modules/$adapter/cli.js" "$direct_root/bin/$binary"
  out="$(run_check "$script" "$direct_root/bin" "$direct_root/curl.log" 2.1.235)"
  assert_result "$adapter direct install" "$out" "2.1.240" "true"
  [ "$(wc -l <"$direct_root/curl.log" | tr -d ' ')" = "1" ] \
    || fail "$adapter direct install did not query upstream exactly once"
  [[ "$(cat "$direct_root/curl.log")" == "$direct_source"* ]] \
    || fail "$adapter direct install did not query $direct_source" "$(cat "$direct_root/curl.log")"

  echo "[PASS] $adapter checks Homebrew installs against Homebrew and direct installs upstream"
}

NPM=https://registry.npmjs.org/
AGY_UPDATER=https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/
check_adapter antigravity agy Caskroom/antigravity-cli "$AGY_UPDATER"
check_adapter claude-code claude Caskroom/claude-code "$NPM"
check_adapter claude-code claude Caskroom/claude-code@latest "$NPM"
check_adapter codex codex Caskroom/codex "$NPM"
check_adapter opencode opencode Cellar/opencode "$NPM"
check_adapter opencode2 opencode2 Cellar/opencode "$NPM"

# OpenCode 1.x installed via Homebrew Core must NOT advertise a 2.x update,
# because 1.x's `opencode upgrade` refuses to cross the 2.x major boundary.
brew_root="$TMP/opencode-1x-brew-2x-guard"
make_brew_install "$brew_root" opencode Cellar/opencode homebrew/core
out="$(env PATH="$brew_root/bin:$SYSTEM_PATH" CURL_LOG="$brew_root/curl.log" \
  MOCK_INSTALLED_VERSION=1.19.6 MOCK_LATEST_VERSION=1.19.6 MOCK_BREW_VERSION=2.5.1 \
  "$MANAGED_ADAPTERS_DIR/opencode/check_update.sh")"
[ "$(printf '%s' "$out" | jq -r '.installedVersion')" = "1.19.6" ] \
  && [ "$(printf '%s' "$out" | jq -r '.latestVersion')" = "1.19.6" ] \
  && [ "$(printf '%s' "$out" | jq -r '.updateAvailable')" = "false" ] \
  || fail "opencode 1.x offered a broken 2.x Homebrew update" "$out"
echo "[PASS] opencode 1.x ignores Homebrew Core 2.x major updates"

# Neither `claude update` (prints brew instructions) nor `agy update` (Google's
# updater) upgrades a Homebrew install, so their manifests' updateCommand must
# run brew itself. Execute the real argv.
check_update_command() {
  local adapter="$1" binary="$2" layout="$3" package_path="$4" expected="$5"
  local root="$TMP/update-command-$adapter-$layout"
  local -a argv=()
  local arg log

  while IFS= read -r arg; do argv+=("$arg"); done \
    < <(jq -r '.updateCommand[]' "$REPO_ROOT/adapters/$adapter/adapter.json")

  mkdir -p "$root/bin"
  for stub in brew "$binary"; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %s "$*" >>"$CMD_LOG"\n' "$stub" >"$root/bin/$stub.stub"
    chmod +x "$root/bin/$stub.stub"
  done
  mv "$root/bin/brew.stub" "$root/bin/brew"

  case "$layout" in
    cask)
      mkdir -p "$(dirname "$root/$package_path")"
      mv "$root/bin/$binary.stub" "$root/$package_path"
      ln -s "$root/$package_path" "$root/bin/$binary"
      ;;
    formula)
      mkdir -p "$(dirname "$root/$package_path")"
      mv "$root/bin/$binary.stub" "$root/$package_path"
      ln -s "../$package_path" "$root/bin/$binary"
      ;;
    native)
      mv "$root/bin/$binary.stub" "$root/bin/$binary"
      ;;
  esac

  log="$root/commands.log"
  (cd "$TMP" && PATH="$root/bin:$SYSTEM_PATH" CMD_LOG="$log" "${argv[@]}") \
    || fail "$adapter updateCommand exited non-zero for a $layout install"
  [ "$(cat "$log")" = "$expected" ] \
    || fail "$adapter updateCommand ran the wrong command for a $layout install" "$(cat "$log")"
}

check_update_command claude-code claude cask Caskroom/claude-code@latest/2.1.231/claude \
  "brew upgrade --cask claude-code@latest"
check_update_command claude-code claude formula Cellar/claude-code/2.1.231/bin/claude \
  "brew upgrade claude-code"
check_update_command claude-code claude native "" "claude update"
echo "[PASS] claude-code updateCommand routes Homebrew installs to brew"

check_update_command antigravity agy cask Caskroom/antigravity-cli/1.2.17,6683332533157888/antigravity \
  "brew upgrade --cask antigravity-cli"
check_update_command antigravity agy native "" "agy update"
echo "[PASS] antigravity updateCommand routes Homebrew installs to brew"

echo "[PASS] Homebrew-managed update checks complete"
