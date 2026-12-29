#!/usr/bin/env bash
# Runs the real `install` scripts against stand-in curl and npm: the maker's
# installer comes first and needs no Node, npm keeps what it already manages and
# is otherwise the last resort, and a failure ends with one line that says why.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT

fail() {
  echo "[FAIL] $1" >&2
  [ -z "${2:-}" ] || echo "$2" >&2
  exit 1
}

node "$REPO_ROOT/scripts/build-install-recipes.mjs" --check || fail "scripts are out of date"

# The system's tools without any real Node, npm, curl or coding agent.
BASE="$TMP/base"
mkdir -p "$BASE"
for tool in bash sh env sed grep cat mkdir rm chmod uname head tail ln touch dirname readlink; do
  ln -s "$(command -v "$tool")" "$BASE/$tool"
done

stub() {
  mkdir -p "$(dirname "$1")"
  cat >"$1"
  chmod +x "$1"
}

# An ordinary user unless a case says root, whoever runs this.
stub "$BASE/id" <<'EOF'
#!/bin/sh
echo "${ID_U:-501}"
EOF

HOME_DIR="" STUBS="" LOG=""
new_case() {
  HOME_DIR="$TMP/$1/home" STUBS="$TMP/$1/stubs" LOG="$TMP/$1/log"
  mkdir -p "$HOME_DIR" "$STUBS"
  : >"$LOG"
}

# curl answers with an installer that writes the binary (ok), stops (broken),
# or with a sign-in page (html); offline, it fails. Nothing may leave https.
make_curl() {
  stub "$STUBS/curl" <<EOF
#!/usr/bin/env bash
url="\${*: -1}"
echo "curl \$url" >>"$LOG"
case "$1" in offline) echo "curl: (6) Could not resolve host" >&2; exit 6 ;; esac
case " \$* " in *" --proto =https --tlsv1.2 "*) ;; *) echo "not https only: \$*" >&2; exit 2 ;; esac
case "$1:\$url" in html:*) echo "<html>Sign in to Wi-Fi</html>"; exit 0 ;; *registry.npmjs.org*) echo '{"name":"opencode-ai","version":"1.19.6"}'; exit 0 ;; esac
case "$1" in
  broken) printf '#!/bin/sh\necho "disk full" >&2; exit 1\n' ;;
  ok) printf '#!/bin/sh\necho "maker args: \$* noninteractive=\$CODEX_NON_INTERACTIVE" >>"$LOG"\nmkdir -p "$DIR"\nprintf "#!/bin/sh\\\\necho $VERSION\\\\n" >"$DIR/$BINARY"\nchmod +x "$DIR/$BINARY"\n[ "$ADAPTER" != opencode ] || cp "$DIR/$BINARY" "$DIR/opencode2"\ncommand -v $BINARY >/dev/null || echo "off PATH" >>"$LOG"\n' ;;
esac
EOF
  ln -sf "$(command -v cp)" "$STUBS/cp"
}

# npm <owns|empty> <exit status of install> [exit status with --prefix]
make_npm() {
  stub "$STUBS/npm" <<EOF
#!/usr/bin/env bash
if [ "\$1" = ls ]; then [ "$1" = owns ]; exit; fi
echo "npm \$*" >>"$LOG"
case "\$*" in *--prefix*) exit ${3:-$2} ;; esac
exit $2
EOF
}

ADAPTER="" BINARY="" NAME="" DIR="" REL="" VERSION="" INSTALL="" OWNER="" OUT="" STATUS=0
recipe() { # adapter, platform, field
  jq -r --arg name "$1" --arg os "$2" --arg field "$3" \
    '.adapters[] | select(.name == $name).install[$os][$field]' "$REPO_ROOT/registry.json"
}
run() { # [VAR=value...]
  STATUS=0
  recipe "$ADAPTER" macos script >"$TMP/install.sh"
  OUT="$(env -i HOME="$HOME_DIR" SHELL=/bin/zsh PATH="$STUBS:$BASE" "$@" "$BASE/bash" "$TMP/install.sh" </dev/null 2>&1)" || STATUS=$?
}

last_line() { printf '%s\n' "$OUT" | sed '/^[[:space:]]*$/d' | tail -n 1; }
expect() { # label, status, last line
  [ "$STATUS" = "$2" ] || fail "$ADAPTER $1: expected exit $2, got $STATUS" "$OUT"
  [ "$(last_line)" = "$3" ] || fail "$ADAPTER $1: expected last line: $3" "$OUT"
}
path_line() { printf "export PATH='%s':\"\$PATH\"" "$1"; }
ran_npm() { grep '^npm' "$LOG" || true; }

check_adapter() {
  ADAPTER="$1" BINARY="$2" NAME="$3" INSTALL="$4" OWNER="$5" VERSION="${6:-9.9.9}"
  local rel="${7:-.local/bin}" url="$8" rc

  new_case "$ADAPTER-clean"; DIR="$HOME_DIR/$rel"; make_curl ok
  mkdir -p "$TMP/$ADAPTER-clean/bootstrap"
  run ZDOTDIR="$TMP/$ADAPTER-clean/bootstrap" ATRIUM_REAL_ZDOTDIR="$HOME_DIR"
  expect "clean computer" 0 "atrium: $NAME is installed at $DIR/$BINARY."
  if [ "$ADAPTER" = codex ]; then
    grep -q 'noninteractive=1' "$LOG" || fail "codex: its installer may ask a question"
  else
    rc="$HOME_DIR/.zshrc"
    [ "$(grep -cxF "$(path_line "$DIR")" "$rc")" = 1 ] || fail "$ADAPTER: not added to PATH in .zshrc"
    [ -z "$(ls -A "$TMP/$ADAPTER-clean/bootstrap")" ] || fail "$ADAPTER: wrote into atrium's own zsh folder"
  fi
  if [ "$ADAPTER" = opencode ]; then
    grep -q -- '--version 1.19.6' "$LOG" || fail "opencode: must ask for 1.x" "$(cat "$LOG")"
    [ ! -e "$DIR/opencode2" ] || fail "opencode: left an opencode2 that starts 1.x"
  fi
  # GitHub's installer stops to ask about PATH when it can't find the program.
  if [ "$ADAPTER" = copilot ]; then
    ! grep -q 'off PATH' "$LOG" || fail "copilot: its installer would stop to ask about PATH"
  fi
  : >"$LOG"
  run
  expect "second run" 0 "atrium: $NAME is already installed at $DIR/$BINARY."
  [ ! -s "$LOG" ] || fail "$ADAPTER: a working copy was touched" "$(cat "$LOG")"
  if [ "$ADAPTER" != codex ]; then
    [ "$(grep -c 'export PATH' "$rc")" = 1 ] || fail "$ADAPTER: PATH line added twice"
  fi

  new_case "$ADAPTER-elsewhere"; DIR="$HOME_DIR/$rel"; make_curl ok; make_npm owns 0
  stub "$STUBS/$BINARY" <<<'#!/bin/sh'
  run
  expect "copy on PATH" 0 "atrium: $NAME is already installed at $STUBS/$BINARY."
  [ ! -s "$LOG" ] || fail "$ADAPTER: a second copy beside the one on PATH" "$(cat "$LOG")"

  new_case "$ADAPTER-npm-owned"; DIR="$HOME_DIR/$rel"; make_curl ok; make_npm owns 0
  run
  [ "$STATUS" = 0 ] && [ "$(ran_npm)" = "npm $INSTALL" ] && ! grep -q "$url" "$LOG" \
    || fail "$ADAPTER: npm's copy must stay with npm" "$(cat "$LOG")"

  new_case "$ADAPTER-npm-local"; DIR="$HOME_DIR/$rel"; make_curl ok; make_npm empty 0
  mkdir -p "$HOME_DIR/.local/lib/node_modules/$OWNER"
  run
  [ "$STATUS" = 0 ] && ran_npm | grep -qF -- "--prefix $HOME_DIR/.local" && ! grep -q "$url" "$LOG" \
    || fail "$ADAPTER: npm's copy under ~/.local must stay there" "$(cat "$LOG")"

  new_case "$ADAPTER-offline"; DIR="$HOME_DIR/$rel"; make_curl offline
  run
  [ "$STATUS" = 1 ] || fail "$ADAPTER offline: expected exit 1" "$OUT"
  case "$(last_line)" in
    "atrium: $NAME was not installed. "*"Check the internet connection.") ;;
    *) fail "$ADAPTER offline: no plain reason" "$OUT" ;;
  esac

  new_case "$ADAPTER-html"; DIR="$HOME_DIR/$rel"; make_curl html
  run
  if [ "$ADAPTER" = opencode ]; then
    expect "sign-in page" 1 "atrium: $NAME was not installed. The newest OpenCode 1 version could not be looked up. A network sign-in page can cause that too. Check the internet connection."
  else
    expect "sign-in page" 1 "atrium: $NAME was not installed. $url answered with something other than an installer. A network sign-in page or a blocked region can cause that."
  fi

  new_case "$ADAPTER-broken"; DIR="$HOME_DIR/$rel"; make_curl broken
  run
  expect "installer stops" 1 "atrium: $NAME was not installed. Its installer stopped with an error, shown above."
  case "$OUT" in *"disk full"*) ;; *) fail "$ADAPTER: the installer's own error is lost" "$OUT" ;; esac

  new_case "$ADAPTER-last-resort"; DIR="$HOME_DIR/$rel"; make_curl broken; make_npm empty 0
  run
  [ "$STATUS" = 0 ] && [ "$(ran_npm)" = "npm $INSTALL" ] || fail "$ADAPTER: npm is the last resort" "$OUT"

  new_case "$ADAPTER-all-fail"; DIR="$HOME_DIR/$rel"; make_curl broken; make_npm empty 1
  run
  expect "everything fails" 1 "atrium: $NAME was not installed. Its installer stopped with an error, shown above. npm could not install it either."

  # npm's own folder is not writable, so the copy goes under ~/.local.
  new_case "$ADAPTER-npm-prefix"; DIR="$HOME_DIR/$rel"; make_curl broken; make_npm empty 1 0
  run
  [ "$STATUS" = 0 ] || fail "$ADAPTER: npm under ~/.local is the last resort" "$OUT"
  grep -qxF "$(path_line "$HOME_DIR/.local/bin")" "$HOME_DIR/.zshrc" || fail "$ADAPTER: ~/.local/bin not added to PATH"
}

# What a new bash finds: atrium opens a login one, other terminals often don't.
bash_finds() { # flags
  env -i HOME="$HOME_DIR" PATH=/usr/bin:/bin TERM=dumb /bin/bash "$1" "command -v $BINARY" 2>/dev/null </dev/null || true
}
check_bash() { # case, login file it starts with, login file that must be used
  new_case "$ADAPTER-bash-$1"; DIR="$HOME_DIR/$REL"; make_curl ok
  [ -z "$2" ] || echo 'export MINE=1' >"$HOME_DIR/$2"
  run SHELL=/bin/bash
  [ "$STATUS" = 0 ] || fail "$ADAPTER with bash, $1" "$OUT"
  [ "$(bash_finds -lic)" = "$DIR/$BINARY" ] || fail "$ADAPTER with bash, $1: a login terminal can't find it"
  [ "$(bash_finds -ic)" = "$DIR/$BINARY" ] || fail "$ADAPTER with bash, $1: a plain terminal can't find it"
  [ -z "$2" ] || grep -qx 'export MINE=1' "$HOME_DIR/$2" || fail "$ADAPTER with bash, $1: $2 lost its own lines"
  for f in .bash_profile .bash_login .profile; do
    [ "$f" = "$3" ] || [ ! -e "$HOME_DIR/$f" ] || fail "$ADAPTER with bash, $1: $f must not be created"
  done
}

# fish is told through its own command, which may be missing or fail.
make_fish() { # exit status
  stub "$STUBS/fish" <<EOF
#!/bin/sh
echo "fish \$1 [\$2] \$3 [\$4]" >>"$LOG"
exit $1
EOF
}

check_adapter claude-code claude "Claude Code" \
  "install -g --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code" \
  @anthropic-ai/claude-code "" "" https://claude.ai/install.sh
check_adapter codex codex Codex "install -g @openai/codex" @openai/codex "" "" \
  https://chatgpt.com/codex/install.sh
check_adapter omp omp "Oh My Pi" "install -g --allow-scripts=bun bun @oh-my-pi/pi-coding-agent" \
  @oh-my-pi/pi-coding-agent "" "" https://omp.sh/install
check_adapter opencode opencode OpenCode "install -g --allow-scripts=opencode-ai opencode-ai" \
  opencode-ai 1.19.6 .opencode/bin https://opencode.ai/install
check_adapter copilot copilot "GitHub Copilot" "install -g @github/copilot" @github/copilot "" "" \
  https://gh.io/copilot-install

# GitHub's installer takes its folder from PREFIX, and root's is /usr/local.
ADAPTER=copilot BINARY=copilot VERSION=9.9.9
new_case copilot-prefix; DIR="$HOME_DIR/custom/bin"; make_curl ok
run PREFIX="$HOME_DIR/custom"
expect "with PREFIX" 0 "atrium: GitHub Copilot is installed at $DIR/copilot."

# Root's copy goes where this test must not write, so the installer only reports
# the folder it was offered. Skipped where a real copy is already there.
if [ ! -e /usr/local/bin/copilot ]; then
  new_case copilot-root
  stub "$STUBS/curl" <<'EOF'
#!/usr/bin/env bash
cat <<'INSTALLER'
#!/bin/sh
echo "first on PATH: ${PATH%%:*}"
exit 1
INSTALLER
EOF
  run ID_U=0
  case "$OUT" in *"first on PATH: /usr/local/bin"*) ;; *) fail "copilot as root: wrong folder" "$OUT" ;; esac
  run
  case "$OUT" in *"first on PATH: $HOME_DIR/.local/bin"*) ;; *) fail "copilot: wrong folder" "$OUT" ;; esac
fi

# Not a tool in ~/.local/bin, which some systems add to every PATH themselves.
ADAPTER=opencode BINARY=opencode REL=.opencode/bin VERSION=1.19.6
check_bash "without startup files" "" .profile
check_bash "with a .bash_profile" .bash_profile .bash_profile
check_bash "with a .bash_login" .bash_login .bash_login
check_bash "with a .profile" .profile .profile

ADAPTER=claude-code BINARY=claude VERSION=9.9.9
new_case claude-code-fish; DIR="$HOME_DIR/.local/bin"; make_curl ok; make_fish 0
run SHELL="$STUBS/fish"
expect "with fish" 0 "atrium: Claude Code is installed at $DIR/claude."
grep -qxF "fish -c [fish_add_path -- \"\$argv[1]\"] -- [$DIR]" "$LOG" || fail "fish: wrong command" "$(cat "$LOG")"

# OpenCode 2: the maker's installer on a clean computer, npm when it fails.
ADAPTER=opencode2 BINARY=opencode VERSION=2.6.7
new_case opencode2-clean; DIR="$HOME_DIR/.opencode/bin"; make_curl ok
run
expect "clean computer" 0 "atrium: OpenCode 2 is installed at $DIR/opencode."
[ "$("$DIR/opencode2")" = 2.6.7 ] || fail "opencode2: no opencode2 command"
new_case opencode2-fish; DIR="$HOME_DIR/.opencode/bin"; make_curl ok; make_fish 1
run SHELL="$STUBS/fish"
[ "$STATUS" = 0 ] || fail "opencode2: a failing fish fails the install" "$OUT"
[ "$("$DIR/opencode2")" = 2.6.7 ] || fail "opencode2: no opencode2 command when fish fails" "$OUT"
case "$OUT" in *"could not add $DIR to PATH in fish."*) ;; *) fail "opencode2: a failing fish is not mentioned" "$OUT" ;; esac
new_case opencode2-offline; DIR="$HOME_DIR/.opencode/bin"; make_curl offline
run
expect offline 1 "atrium: OpenCode 2 was not installed. The installer from https://opencode.ai/v2/install failed. Check the internet connection."
new_case opencode2-npm; DIR="$HOME_DIR/.opencode/bin"; make_curl broken; make_npm empty 0
run
[ "$STATUS" = 0 ] && [ "$(ran_npm)" = "npm install -g --allow-scripts=@opencode/cli @opencode/cli" ] \
  || fail "opencode2: npm is the last resort" "$OUT"

# What a new terminal of this shell finds, started as atrium starts it.
shell_finds() { # shell, command
  env -i HOME="$HOME_DIR" PATH="${3:-/usr/bin:/bin}" TERM=dumb "$1" -l -i -c "command -v $2" 2>/dev/null </dev/null | tail -n 1
}

# The real shells, with a home folder whose name each of them would read as code.
for name in bash zsh fish; do
  shell="$(command -v "$name")" || { echo "[SKIP] no $name here"; continue; }
  # Not a tool in ~/.local/bin, for the same reason as above.
  ADAPTER=opencode
  new_case "odd-$name"
  HOME_DIR="$TMP/odd-$name/Jo's \$HOME \$(echo x) \`y\` \"q\""
  DIR="$HOME_DIR/.opencode/bin"
  stub "$STUBS/curl" <<<'#!/bin/sh
case "$*" in *registry.npmjs.org*) echo "{\"version\":\"1.19.6\"}"; exit ;; esac
cat <<"EOF"
#!/bin/sh
mkdir -p "$HOME/.opencode/bin"; printf "#!/bin/sh\necho 1.19.6\n" >"$HOME/.opencode/bin/opencode"; chmod +x "$HOME/.opencode/bin/opencode"
EOF'
  mkdir -p "$HOME_DIR"
  run SHELL="$shell"
  expect "in an odd folder with $name" 0 "atrium: OpenCode is installed at $DIR/opencode."
  [ "$(shell_finds "$shell" opencode)" = "$DIR/opencode" ] || fail "a new $name can't find a tool in an odd folder" "$OUT"

  # OpenCode 2 is there under the name `opencode` only, wherever it came from.
  ADAPTER=opencode2
  for had in on-path own-folder upgraded; do
    new_case "opencode2-$had-$name"
    DIR="$HOME_DIR/.opencode/bin"
    make_curl offline
    case "$had" in
      on-path) stub "$STUBS/opencode" <<<'#!/bin/sh
echo 2.6.7' ;;
      own-folder) stub "$DIR/opencode" <<<'#!/bin/sh
echo 2.6.7' ;;
      upgraded) stub "$STUBS/opencode" <<EOF ;;
#!/bin/sh
[ "\$1" = upgrade ] && { : >"$HOME_DIR/upgraded"; exit; }
[ -e "$HOME_DIR/upgraded" ] && echo 2.6.7 || echo 1.19.6
EOF
    esac
    run SHELL="$shell"
    [ "$STATUS" = 0 ] || fail "opencode2 $had: failed" "$OUT"
    [ "$(shell_finds "$shell" opencode2)" = "$DIR/opencode2" ] || fail "opencode2 $had: a new $shell can't find it" "$OUT"
    [ "$("$DIR/opencode2")" = 2.6.7 ] || fail "opencode2 $had: opencode2 isn't OpenCode 2"
    run SHELL="$shell"
    [ "$STATUS" = 0 ] || fail "opencode2 $had, again: failed" "$OUT"
  done
done

# npm's OpenCode 2 brings `opencode2` along: nothing is added.
ADAPTER=opencode2
new_case opencode2-npm-copy; make_curl offline
for name in opencode opencode2; do stub "$STUBS/$name" <<<'#!/bin/sh
echo 2.6.7'; done
run
expect "npm's copy is there" 0 "atrium: OpenCode 2 (2.6.7) is already installed at $STUBS/opencode."
[ -z "$(ls -A "$HOME_DIR")" ] || fail "opencode2: something was added beside npm's copy" "$(ls -A "$HOME_DIR")"

# atrium keeps the PATH it started with, so its update check and update command
# must find a copy the maker's installer added later.
for entry in claude-code:claude:.local/bin codex:codex:.local/bin omp:omp:.local/bin \
  opencode:opencode:.opencode/bin opencode2:opencode2:.opencode/bin; do
  IFS=: read -r name binary dir <<<"$entry"
  new_case "$name-update"
  stub "$HOME_DIR/$dir/$binary" <<<"#!/bin/sh
echo \"ran \$*\" >>\"$LOG\""
  env -i HOME="$HOME_DIR" PATH="$BASE" "$BASE/bash" -c \
    "$(jq -r '.updateCommand[2]' "$REPO_ROOT/adapters/$name/adapter.json")" >/dev/null 2>&1 || true
  grep -q '^ran .*\(update\|upgrade\)' "$LOG" || fail "$name: its update command misses ~/$dir" "$(cat "$LOG")"
  : >"$LOG"
  ln -sf "$(command -v jq)" "$STUBS/jq"
  make_curl offline
  OUT="$(env -i HOME="$HOME_DIR" PATH="$STUBS:$BASE" "$BASE/bash" "$REPO_ROOT/adapters/$name/check_update.sh" 2>&1 || true)"
  case "$OUT" in *"$binary not found"*) fail "$name: its update check misses ~/$dir" "$OUT" ;; esac
  grep -q '^ran .*version' "$LOG" || fail "$name: its update check never ran the copy in ~/$dir" "$OUT"
done

# OpenCode 1's own upgrade writes an opencode2 that starts 1.x. The update drops
# the one it made and leaves one that was there.
for had in no yes; do
  new_case "opencode-upgrade-$had"
  DIR="$HOME_DIR/.opencode/bin"
  mkdir -p "$DIR"
  [ "$had" = no ] || echo mine >"$DIR/opencode2"
  stub "$STUBS/opencode" <<EOF
#!/bin/sh
[ "\$1" != upgrade ] || { echo upgrade >>"$LOG"; [ -e "$DIR/opencode2" ] || echo shim >"$DIR/opencode2"; exit 4; }
EOF
  STATUS=0
  env -i HOME="$HOME_DIR" PATH="$STUBS:$BASE" "$BASE/bash" -c \
    "$(jq -r '.updateCommand[2]' "$REPO_ROOT/adapters/opencode/adapter.json")" || STATUS=$?
  [ "$STATUS" = 4 ] && [ "$(cat "$LOG")" = upgrade ] || fail "opencode upgrade: its status is lost ($STATUS)"
  [ "$had" = "$([ -e "$DIR/opencode2" ] && echo yes || echo no)" ] || fail "opencode upgrade: wrong opencode2 (had: $had)"
done

# Copilot's Mac and Linux run GitHub's one installer; Windows stays with winget.
[ "$(recipe copilot macos cmd)" = "$(recipe copilot linux cmd)" ] || fail "copilot: Linux and macOS cmd differ"
[ "$(recipe copilot windows script)" = null ] || fail "copilot: Windows keeps its cmd"
for name in claude-code codex omp opencode opencode2 copilot; do
  [ "$(recipe "$name" linux script)" = "$(recipe "$name" macos script)" ] || fail "$name: Linux and macOS differ"
  # Windows PowerShell reads a file without a byte order mark in the local codepage.
  if recipe "$name" windows script | LC_ALL=C grep -q '[^ -~]'; then fail "$name: its Windows script must be plain ASCII"; fi
done

# `cmd` is typed into a terminal. macOS drops a line over 1024 bytes when the
# shell is still starting. opencode2's was already longer.
while IFS=$'\t' read -r name length; do
  [ "$name" = opencode2 ] || [ "$length" -lt 1000 ] || fail "$name: its macOS cmd is too long to type ($length)"
done < <(jq -r '.adapters[] | select(.install.macos) | [.name, (.install.macos.cmd | length)] | @tsv' "$REPO_ROOT/registry.json")

# Git Bash empties `$name` inside double quotes before PowerShell sees it: each
# Windows `cmd` must arrive exactly as written.
new_case windows
stub "$STUBS/powershell" <<'EOF'
#!/usr/bin/env bash
printf '%s' "$5"
EOF
while IFS=$'\t' read -r name encoded; do
  cmd="$(printf '%s' "$encoded" | jq -rR '@base64d')"
  case "$cmd" in "powershell -NoProfile -ExecutionPolicy Bypass -Command "*) ;; *) continue ;; esac
  written="${cmd#powershell -NoProfile -ExecutionPolicy Bypass -Command ?}"
  written="${written%?}"
  arrived="$(env -i PATH="$STUBS:$BASE" "$BASE/bash" -c "$cmd")"
  [ "$arrived" = "$written" ] || fail "$name: Git Bash changes its Windows recipe" "$arrived"
done < <(jq -r '.adapters[] | select(.install.windows) | [.name, (.install.windows.cmd | @base64)] | @tsv' "$REPO_ROOT/registry.json")

# The Windows scripts, wherever PowerShell is: CI has it, a Mac often doesn't.
if command -v pwsh >/dev/null; then
  run_windows() { # case, what the download answers with
    new_case "windows-$1"
    # A user name PowerShell would read as a pattern, or as code.
    LOCAL="$TMP/windows-$1/Jo & [Co] \$x/local"
    DIR="$LOCAL/Programs/OpenAI/Codex/bin"
    mkdir -p "$LOCAL" "$TMP/windows-$1/tmp"
    stub "$STUBS/powershell" <<<"#!/bin/sh
exec \"$(command -v pwsh)\" \"\$@\""
    {
      printf 'function Invoke-WebRequest { %s }\n' "$2"
      recipe codex windows script
    } >"$TMP/install.ps1"
    STATUS=0
    OUT="$(env HOME="$HOME_DIR" LOCALAPPDATA="$LOCAL" TMPDIR="$TMP/windows-$1/tmp" PATH="$STUBS:$BASE" EXE="$DIR/codex.exe" \
      "$(command -v pwsh)" -NoProfile -File "$TMP/install.ps1" 2>&1)" || STATUS=$?
    [ -z "$(find "$TMP/windows-$1/tmp" -name 'atrium-install-*')" ] || fail "windows $1: left its download behind"
  }
  # Windows PowerShell and PowerShell 7 each say in their own way where it came from.
  from() { printf "BaseResponse = @{ ResponseUri = [uri]'%s' }" "$1"; }
  from7() { printf "BaseResponse = @{ RequestMessage = @{ RequestUri = [uri]'%s' } }" "$1"; }
  page() { printf "[pscustomobject]@{ Content = '%s'; %s }" "$1" "${2:-$(from https://cdn.example/install.ps1)}"; }
  writes='$null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($env:EXE)); Set-Content -LiteralPath $env:EXE "#!/bin/sh"; chmod +x $env:EXE'
  ADAPTER="codex on Windows"
  run_windows ok "$(page "<# comment #> $writes")"
  expect "clean computer" 0 "atrium: Codex is installed at $DIR/codex.exe."
  run_windows bytes "[pscustomobject]@{ Content = [Text.Encoding]::UTF8.GetBytes('$writes'); $(from7 https://cdn.example/install.ps1) }"
  expect "a download without a text type" 0 "atrium: Codex is installed at $DIR/codex.exe."
  for where in from from7; do
    run_windows "http-$where" "$(page "$writes" "$($where http://portal.example/login)")"
    expect "a download that left https" 1 "atrium: Codex was not installed. https://chatgpt.com/codex/install.ps1 led to http://portal.example/login, which is not a secure address. A network sign-in page can cause that."
    [ ! -e "$DIR/codex.exe" ] || fail "windows: ran an installer that didn't come over https"
  done
  run_windows unknown "[pscustomobject]@{ Content = '$writes' }"
  [ "$STATUS" = 1 ] || fail "windows: ran an installer from an unknown address" "$OUT"
  run_windows offline 'throw "no such host"'
  expect offline 1 "atrium: Codex was not installed. Its installer could not be downloaded from https://chatgpt.com/codex/install.ps1. Check the internet connection."
  case "$OUT" in *"no such host"*) ;; *) fail "windows offline: the error is lost" "$OUT" ;; esac
  for body in ' <!DOCTYPE html><p>Sign in</p>' ''; do
    run_windows "page-${#body}" "$(page "$body")"
    expect "sign-in page" 1 "atrium: Codex was not installed. https://chatgpt.com/codex/install.ps1 answered with something other than an installer. A network sign-in page or a blocked region can cause that."
  done
  run_windows half "$(page "$writes; Write-Host -NoNewline disk full; exit 3")"
  expect "installer stops after writing the program" 1 "atrium: Codex was not installed. Its installer stopped with an error, shown above."

  # OpenCode 2 under the name `opencode` only gets the name atrium starts.
  new_case windows-opencode2
  stub "$STUBS/opencode" <<<'#!/bin/sh
echo 2.6.7'
  recipe opencode2 windows script >"$TMP/install.ps1"
  for time in first second; do
    STATUS=0
    OUT="$(env HOME="$HOME_DIR" PATH="$STUBS:$BASE" "$(command -v pwsh)" -NoProfile -File "$TMP/install.ps1" 2>&1)" || STATUS=$?
    [ "$STATUS" = 0 ] || fail "opencode2 on Windows, $time run" "$OUT"
  done
  [ "$(cat "$STUBS/opencode2.cmd")" = '@"%~dp0opencode" %*' ] || fail "opencode2 on Windows: wrong opencode2.cmd" "$(cat "$STUBS/opencode2.cmd")"
else
  echo "[SKIP] Windows scripts: no pwsh here"
fi

echo "[OK] install scripts"
