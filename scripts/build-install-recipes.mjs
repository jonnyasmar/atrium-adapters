#!/usr/bin/env node
// The `install.<platform>.script` recipes in registry.json, for the tools whose
// maker ships an installer that needs no Node. They are built here because the
// tools share the same steps, and copies edited by hand drift.
//
//   node scripts/build-install-recipes.mjs           # write registry.json
//   node scripts/build-install-recipes.mjs --check   # fail if it is out of date
//
// An atrium that knows `script` saves it to a file and runs that, with bash or
// PowerShell. An older one ignores it and types `cmd` into a terminal, so `cmd`
// must stay short: macOS drops a typed line over 1024 bytes when the shell is
// still starting. The adapter.json schema older versions check refuses unknown
// keys, so `script` is only in registry.json.
//
// The steps, on every system:
//   1. A copy that runs is left alone.
//   2. A copy npm manages stays with npm: no second one beside it.
//   3. The maker's installer.
//   4. npm, only if that failed and npm is there.
//   5. A last line starting "atrium:" that says what happened and why. atrium
//      shows the user "atrium: X was not installed. <reason>" as the error.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");

/** The makers' addresses redirect: nothing on the way may leave https. */
const CURL = "curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20";

export const TOOLS = {
  "claude-code": {
    title: "Claude Code",
    command: "claude",
    npm: {
      owner: "@anthropic-ai/claude-code",
      flags: "--allow-scripts=@anthropic-ai/claude-code",
      packages: "@anthropic-ai/claude-code",
    },
    unix: {
      url: "https://claude.ai/install.sh",
      dir: "$HOME/.local/bin",
      run: "bash",
      addPath: true,
    },
    windows: {
      url: "https://claude.ai/install.ps1",
      dir: "Join-Path $env:USERPROFILE .local\\bin",
      addPath: true,
    },
  },
  codex: {
    title: "Codex",
    command: "codex",
    npm: { owner: "@openai/codex", flags: "", packages: "@openai/codex" },
    unix: {
      url: "https://chatgpt.com/codex/install.sh",
      dir: "${CODEX_INSTALL_DIR:-$HOME/.local/bin}",
      run: "CODEX_NON_INTERACTIVE=1 sh",
    },
    windows: {
      url: "https://chatgpt.com/codex/install.ps1",
      dir: "if ($env:CODEX_INSTALL_DIR) { $env:CODEX_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA Programs\\OpenAI\\Codex\\bin }",
      before: "$env:CODEX_NON_INTERACTIVE = 1",
    },
  },
  omp: {
    title: "Oh My Pi",
    command: "omp",
    npm: {
      owner: "@oh-my-pi/pi-coding-agent",
      flags: "--allow-scripts=bun",
      packages: "bun @oh-my-pi/pi-coding-agent",
    },
    unix: {
      url: "https://omp.sh/install",
      dir: "${PI_INSTALL_DIR:-$HOME/.local/bin}",
      run: "sh",
      addPath: true,
    },
    windows: {
      url: "https://omp.sh/install.ps1",
      dir: "if ($env:PI_INSTALL_DIR) { $env:PI_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA omp }",
    },
  },
  opencode: {
    title: "OpenCode",
    command: "opencode",
    npm: {
      owner: "opencode-ai",
      flags: "--allow-scripts=opencode-ai",
      packages: "opencode-ai",
    },
    unix: {
      url: "https://opencode.ai/install",
      dir: "$HOME/.opencode/bin",
      // The maker's installer now defaults to OpenCode 2, which is its own
      // adapter, so this one asks for the newest 1.x by number.
      env: "export OPENCODE_DISABLE_AUTOUPDATE=1",
      before:
        `v="$(${CURL} https://registry.npmjs.org/opencode-ai/latest 2>/dev/null | sed -n "s/.*\\"version\\":\\"\\(1[.][0-9.]*\\)\\".*/\\1/p")"`,
      refuse: [
        [
          '[ -e "$b/opencode2" ]',
          "$b already holds OpenCode 2, which this would replace.",
        ],
        ['[ -z "$v" ]', "The newest OpenCode 1 version could not be looked up. A network sign-in page can cause that too. Check the internet connection."],
      ],
      run: 'bash -s -- --no-modify-path --version "$v"',
      // It also writes an `opencode2` that starts this 1.x copy, and atrium
      // would list that as OpenCode 2.
      after: 'rm -f "$b/opencode2"',
      addPath: true,
    },
    // The maker has no Windows installer that runs without Git Bash.
    windows: null,
  },
  copilot: {
    title: "GitHub Copilot",
    command: "copilot",
    npm: { owner: "@github/copilot", flags: "", packages: "@github/copilot" },
    unix: {
      url: "https://gh.io/copilot-install",
      dir: "${PREFIX:-$HOME/.local}/bin",
      // As root, the maker's installer puts it under /usr/local instead.
      env: '[ "$(id -u)" != 0 ] || b="${PREFIX:-/usr/local}/bin"',
      // It asks, in the terminal, whether to edit a startup file unless it can
      // already find the program. Nothing answers that question here.
      run: 'PATH="$b:$PATH" bash',
      addPath: true,
    },
    // winget is GitHub's own Windows route and needs no Node, so Windows keeps
    // its `cmd`.
    windows: "cmd",
  },
};

const joinSteps = (steps) => steps.filter(Boolean).join("; ");
const lines = (steps) => `${steps.filter(Boolean).join("\n")}\n`;

/**
 * Adds `$b` to the PATH of new terminals, for makers that only print a hint. A
 * login bash, which atrium opens, reads the first of three files and no
 * `.bashrc`; other terminals open a bash that reads only `.bashrc`.
 */
export const UNIX_ADD_PATH =
  'path() { case ":$PATH:" in *":$b:"*) return ;; esac; ' +
  'case "${SHELL##*/}" in ' +
  `fish) "$SHELL" -c 'fish_add_path -- "$argv[1]"' -- "$b" || echo "atrium: could not add $b to PATH in fish." ;; ` +
  'zsh) path_in "${ZDOTDIR:-$HOME}/.zshrc" ;; ' +
  'bash) path_in "$HOME/.bashrc"; ' +
  'for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do [ ! -e "$f" ] || break; done; path_in "$f" ;; ' +
  '*) path_in "$HOME/.profile" ;; esac; }; ' +
  `path_in() { l="export PATH='$(printf %s "$b" | sed "s/'/'\\\\\\\\''/g")':\\"\\$PATH\\""; ` +
  'grep -qsxF "$l" "$1" || printf "\\n# Added by atrium for %s\\n%s\\n" "$n" "$l" >>"$1" || ' +
  'echo "atrium: could not add $b to PATH in $1."; }';

/** zsh panes point ZDOTDIR at atrium's own folder; installers must see the user's. */
export const UNIX_REAL_ZDOTDIR =
  '[ -z "${ATRIUM_REAL_ZDOTDIR:-}" ] || export ZDOTDIR="$ATRIUM_REAL_ZDOTDIR"';

export function unixScript(tool) {
  const { title, command, npm, unix } = tool;
  const install = `npm install -g${npm.flags && ` ${npm.flags}`}`;
  const local = `${install} --prefix "$HOME/.local" ${npm.packages}`;
  const asLocal = `${local} && { b="$HOME/.local/bin"; path; exit 0; }`;
  const withNpm = `${install} ${npm.packages} && exit 0; ${asLocal}`;
  const kept = 'echo "atrium: npm already manages $n here, so npm installs it."';
  const refused = (unix.refuse ?? [])
    .map(([test, reason]) => `elif ${test}; then r="${reason}"; `)
    .join("");
  return lines([
    `n="${title}"; b="${unix.dir}"; u=${unix.url}; r=""`,
    UNIX_REAL_ZDOTDIR,
    unix.env,
    'stop() { printf "\\natrium: %s was not installed. %s\\n" "$n" "$1" >&2; exit 1; }',
    UNIX_ADD_PATH,
    `x="$(command -v ${command})" || x="$b/${command}"`,
    'if [ -x "$x" ] && "$x" --version >/dev/null 2>&1; then ' +
      (unix.addPath ? `[ "$x" != "$b/${command}" ] || path; ` : "") +
      'echo "atrium: $n is already installed at $x."; exit 0; fi',
    `if command -v npm >/dev/null; then ` +
      `if [ -d "$HOME/.local/lib/node_modules/${npm.owner}" ]; then ${kept}; ${asLocal}; stop "npm failed, as shown above."; ` +
      `elif npm ls -g --depth=0 ${npm.owner} >/dev/null 2>&1; then ${kept}; ${install} ${npm.packages} && exit 0; stop "npm failed, as shown above."; fi; fi`,
    unix.before,
    `if ! command -v curl >/dev/null; then r="Its installer needs curl, which is missing here."; ` +
      refused +
      `elif ! s="$(${CURL} "$u")"; then r="Its installer could not be downloaded from $u. Check the internet connection."; ` +
      `elif [ "\${s:0:2}" != "#!" ]; then r="$u answered with something other than an installer. A network sign-in page or a blocked region can cause that."; ` +
      `elif printf "%s\\n" "$s" | ${unix.run} && "$b/${command}" --version >/dev/null 2>&1; then ` +
      joinSteps([
        unix.after,
        unix.addPath && "path",
        `printf "\\natrium: %s is installed at %s.\\n" "$n" "$b/${command}"`,
        "exit 0",
      ]) +
      `; else r="Its installer stopped with an error, shown above."; fi`,
    `if command -v npm >/dev/null; then echo "atrium: $r Trying npm."; ${withNpm}; ` +
      `r="$r npm could not install it either."; fi`,
    'stop "$r"',
  ]);
}

// Keeps %VAR% entries unexpanded, which [Environment]::SetEnvironmentVariable
// would freeze, then removes a variable that never existed: that is what tells
// running programs the environment changed.
const WINDOWS_ADD_PATH =
  '$k = Get-Item "HKCU:\\Environment"; ' +
  '$u = $k.GetValue("Path", $null, "DoNotExpandEnvironmentNames"); ' +
  'if (([Environment]::ExpandEnvironmentVariables([string]$u) -split ";") -notcontains $b) { ' +
  '$w = if ($u) { $u.TrimEnd(";") + ";" + $b } else { $b }; ' +
  'Set-ItemProperty "HKCU:\\Environment" -Name Path -Value $w -Type ExpandString; ' +
  '[Environment]::SetEnvironmentVariable("ATRIUM_PATH_CHANGED", [NullString]::Value, "User") }';

const windowsNpm = (flags, packages) =>
  ["npm install -g", flags, packages]
    .flatMap((part, i) => (i === 0 ? part : part.split(" ").filter(Boolean).map((word) => `"${word}"`)))
    .join(" ");

export function windowsScript(tool) {
  const { title, command, npm, windows } = tool;
  const withNpm = `${windowsNpm(npm.flags, npm.packages)}; if ($LASTEXITCODE -eq 0) { exit 0 }`;
  // The blank line starts it on a row of its own, whatever a tool printed last.
  const say = (text) => `Write-Host; Write-Host "atrium: ${text}"`;
  const failed = (reason) => `${say(`${title} was not installed. ${reason}`)}; exit 1`;
  const found = `$c = Get-Command ${command} -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1`;
  const ok =
    "$ok = { param($e) if ($e -and (Test-Path -LiteralPath $e)) { $null = & $e --version 2>$null; $LASTEXITCODE -eq 0 } else { $false } }";
  if (!windows) {
    return lines([
      found,
      ok,
      `if ($c -and (& $ok $c.Source)) { ${say(`${title} is already installed at $($c.Source).`)}; exit 0 }`,
      `if (Get-Command npm -ErrorAction SilentlyContinue) { ${withNpm}; ${failed("npm failed, as shown above.")} }`,
      failed(
        "On Windows it comes through npm, which is part of Node.js. Install Node.js from https://nodejs.org and try again.",
      ),
    ]);
  }
  return lines([
    `$b = ${windows.dir}`,
    `$d = Join-Path $b ${command}.exe`,
    found,
    "$x = if ($c) { $c.Source } else { $d }",
    windows.addPath && `$path = { ${WINDOWS_ADD_PATH} }`,
    ok,
    `if (& $ok $x) { ${windows.addPath ? "if ($x -eq $d) { & $path }; " : ""}${say(`${title} is already installed at $x.`)}; exit 0 }`,
    "$npm = Get-Command npm -ErrorAction SilentlyContinue",
    `if ($npm) { $null = npm ls -g --depth=0 "${npm.owner}" 2>$null; if ($LASTEXITCODE -eq 0) { ` +
      `${say(`npm already manages ${title} here, so npm installs it.`)}; ${withNpm}; ${failed("npm failed, as shown above.")} } }`,
    windows.before,
    `$u = "${windows.url}"; $s = $null; $r = $null`,
    // 3072 is TLS 1.2, which an older Windows doesn't offer by itself.
    "try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; " +
      '$ProgressPreference = "SilentlyContinue"; ' +
      "$w = Invoke-WebRequest -UseBasicParsing -TimeoutSec 20 -Uri $u -ErrorAction Stop; " +
      // Windows PowerShell follows a redirect that leaves https. It and
      // PowerShell 7 name the address the download came from differently.
      "$a = $w.BaseResponse.ResponseUri; if (-not $a) { $a = $w.BaseResponse.RequestMessage.RequestUri }; " +
      'if ($a.Scheme -ne "https") { $r = "$u led to $a, which is not a secure address. A network sign-in page can cause that." } ' +
      "else { $s = $w.Content; if ($s -is [byte[]]) { $s = [Text.Encoding]::UTF8.GetString($s) } } } " +
      'catch { Write-Host $_.Exception.Message; $r = "Its installer could not be downloaded from $u. Check the internet connection." }',
    // A page starts with a tag; `<#` opens a comment in PowerShell.
    'if (-not $r -and ($s -notmatch "\\S" -or $s -match "^[\\s\\uFEFF]*<(?!#)")) { ' +
      '$r = "$u answered with something other than an installer. A network sign-in page or a blocked region can cause that." }',
    // In its own process, since the makers' scripts call `exit`. The mark tells
    // Windows PowerShell the file is UTF-8.
    'if (-not $r) { $f = Join-Path ([IO.Path]::GetTempPath()) "atrium-install-$PID.ps1"; ' +
      "[IO.File]::WriteAllText($f, $s, (New-Object Text.UTF8Encoding $true)); " +
      "try { powershell -NoProfile -ExecutionPolicy Bypass -File $f; $e = $LASTEXITCODE } " +
      "finally { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }; " +
      `if ($e -eq 0 -and (& $ok $d)) { ${windows.addPath ? "& $path; " : ""}${say(`${title} is installed at $d.`)}; exit 0 }; ` +
      '$r = "Its installer stopped with an error, shown above." }',
    `if ($npm) { ${say("$r Trying npm.")}; ${withNpm}; $r = "$r npm could not install it either." }`,
    failed("$r"),
  ]);
}

export function installScripts(tool) {
  const unix = unixScript(tool);
  const windows = tool.windows === "cmd" ? undefined : windowsScript(tool);
  return { macos: unix, linux: unix, windows };
}

/**
 * OpenCode 2's first step. atrium starts it as `opencode2`, which the checks may
 * have to make in ~/.opencode/bin: whichever way the script succeeds, a new
 * terminal must find it there.
 */
const OPENCODE2_PATH = joinSteps([
  'n="OpenCode 2"',
  UNIX_REAL_ZDOTDIR,
  UNIX_ADD_PATH,
  'found_later() { c=$?; b="$HOME/.opencode/bin"; ' +
    '[ $c != 0 ] || [ ! -x "$b/opencode2" ] || command -v opencode2 >/dev/null 2>&1 || path; exit $c; }',
  "trap found_later EXIT",
]);

/** OpenCode 2's last step: nothing is installed yet, so the maker's installer, then npm. */
export function opencode2FreshInstall() {
  const npm = "npm install -g --allow-scripts=@opencode/cli @opencode/cli";
  return joinSteps([
    'b="$HOME/.opencode/bin"',
    'if { [ ! -e "$b/opencode2" ] || [ "$(sed -n 2p "$b/opencode2" 2>/dev/null)" = "# atrium-opencode2-shim" ]; } && ' +
      `s="$(${CURL} https://opencode.ai/v2/install)" && ` +
      '[ "${s:0:2}" = "#!" ] && ' +
      'printf "%s\\n" "$s" | bash -s -- --no-modify-path && is_v2 "$b/opencode"; then x="$b/opencode"; ensure_shim "$x" || exit 1; ' +
      'printf "\\natrium: OpenCode 2 is installed at %s.\\n" "$x"; exit 0; fi',
    'command -v npm >/dev/null 2>&1 || { printf "\\natrium: OpenCode 2 was not installed. The installer from https://opencode.ai/v2/install failed. Check the internet connection.\\n" >&2; exit 1; }',
    `echo "atrium: The installer from https://opencode.ai/v2/install failed. Trying npm."; ${npm} && exit 0`,
    '{ printf "\\natrium: OpenCode 2 was not installed. Its installer and npm both failed, as shown above.\\n" >&2; exit 1; }',
  ]);
}

// Also typed as `cmd` by older versions, into Git Bash or PowerShell. Only single
// quotes keep `$` intact in both, and PowerShell 5.1 drops inner double quotes,
// so it holds neither kind; a comma in a message would print as a space.
const OPENCODE2_WINDOWS = (() => {
  const version =
    "Select-String -Pattern [0-9]+\\.[0-9]+\\.[0-9]+ | ForEach-Object { $_.Matches[0].Value } | Select-Object -First 1";
  const npm = "npm install -g --allow-scripts=@opencode/cli @opencode/cli";
  const failed = "Write-Host; Write-Host atrium: OpenCode 2 was not installed.";
  return joinSteps([
    "$major = { param($e) $v = & $e --version 2>$null | " + version + "; if ($v) { [int]$v.Split([char]46)[0] } else { 0 } }",
    "$c = Get-Command opencode -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1",
    "$m = if ($c) { & $major $c.Source } else { 0 }",
    // atrium starts it as `opencode2`, which only npm's copy brings along.
    "$named = { if (-not (Get-Command opencode2 -ErrorAction SilentlyContinue)) { $q = [char]34; $f = Split-Path $c.Source -Leaf; " +
      "Set-Content -LiteralPath (Join-Path (Split-Path $c.Source) opencode2.cmd) -Value `@$q%~dp0$f$q` %* } }",
    "if ($m -ge 2) { & $named; Write-Host atrium: OpenCode 2 is already installed at $c.Source; exit 0 }",
    "$npm = Get-Command npm -ErrorAction SilentlyContinue",
    "if ($m -eq 1) { Write-Host atrium: upgrading OpenCode 1 to OpenCode 2. This replaces your OpenCode 1.; " +
      "$owned = $false; if ($npm) { $null = npm ls -g --depth=0 opencode-ai 2>$null; $owned = $LASTEXITCODE -eq 0 }; " +
      "if ($owned) { npm uninstall -g opencode-ai; " +
      `if ($LASTEXITCODE -ne 0) { ${failed} npm could not remove OpenCode 1.; exit 1 } } ` +
      "else { & $c.Source upgrade --major; if ((& $major $c.Source) -ge 2) { & $named; exit 0 }; " +
      `${failed} OpenCode 1 could not upgrade itself as shown above.; exit 1 } }`,
    `if (-not $npm) { ${failed} On Windows it comes through npm which is part of Node.js. Install Node.js from https://nodejs.org and try again.; exit 1 }`,
    `${npm}; if ($LASTEXITCODE -eq 0) { exit 0 }; ${failed} npm failed as shown above.; exit 1`,
  ]);
})();

/** Replaces only these strings after `from`, so the file keeps its formatting. */
export function withRecipes(text, from, recipes) {
  const string = '"(?:[^"\\\\]|\\\\.)*"';
  const field = new RegExp(`"cmd": (${string})(,\\s*"script": ${string})?`, "g");
  let at = text.indexOf('"install": {', from);
  let out = text;
  for (const platform of ["macos", "linux", "windows"]) {
    at = out.indexOf(`"${platform}": {`, at);
    field.lastIndex = at;
    const old = field.exec(out);
    const { cmd, script } = recipes[platform];
    const indent = /[ \t]*$/.exec(out.slice(0, old.index))[0];
    const next =
      `"cmd": ${cmd ? JSON.stringify(cmd) : old[1]}` +
      (script ? `,\n${indent}"script": ${JSON.stringify(script)}` : "");
    out = out.slice(0, old.index) + next + out.slice(field.lastIndex);
    at = old.index + next.length;
  }
  return out;
}

function main() {
  const check = process.argv.includes("--check");
  const stale = [];
  const update = (file, name, recipes) => {
    const path = join(root, file);
    const text = readFileSync(path, "utf8");
    const from = text.indexOf(`"name": "${name}"`);
    if (from < 0) throw new Error(`${file}: no ${name}`);
    const next = withRecipes(text, from, recipes);
    JSON.parse(next);
    if (next === text) return;
    stale.push(file);
    if (!check) writeFileSync(path, next);
  };
  for (const [name, tool] of Object.entries(TOOLS)) {
    const { macos, linux, windows } = installScripts(tool);
    update("registry.json", name, {
      macos: { script: macos },
      linux: { script: linux },
      windows: { script: windows },
    });
  }
  const manifest = "adapters/opencode2/adapter.json";
  const { install } = JSON.parse(readFileSync(join(root, manifest), "utf8"));
  // Everything before its npm step: the checks for a copy that is already there.
  const [, checks] = /^bash -c '([^']*?)command -v npm >\/dev\/null 2>&1 \|\| \{ echo/.exec(install.macos.cmd);
  const script = `${OPENCODE2_PATH}\n${checks}${opencode2FreshInstall()}\n`;
  const windows = {
    cmd: `powershell -NoProfile -ExecutionPolicy Bypass -Command '${OPENCODE2_WINDOWS}'`,
  };
  update(manifest, "opencode2", { macos: {}, linux: {}, windows });
  update("registry.json", "opencode2", {
    macos: { script },
    linux: { script },
    windows: { ...windows, script: `${OPENCODE2_WINDOWS}\n` },
  });
  if (check && stale.length > 0) {
    console.error(
      `install recipes out of date in ${[...new Set(stale)].join(", ")}: run node scripts/build-install-recipes.mjs`,
    );
    process.exitCode = 1;
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) main();
