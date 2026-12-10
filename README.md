# atrium Adapter SDK

This is the adapter registry and SDK for [atrium](https://getatrium.dev). Adapters are shell-script plugins that teach atrium how to detect, launch, resume, and manage AI coding tools. Each adapter is a self-contained directory: one JSON manifest and a small set of bash scripts. No compiled code, no runtime dependencies beyond `jq` and standard POSIX utilities.

---

## Quick Start: Build Your First Adapter

Create a working adapter for a hypothetical tool called `mytool`. Every file below is copy-pasteable.

### 1. Create the directory and manifest

```bash
mkdir -p ~/.atrium/adapters/mytool && cd ~/.atrium/adapters/mytool
```

Create `adapter.json`:

```json
{
  "sdkVersion": 2,
  "name": "mytool",
  "displayName": "My Tool",
  "description": "My AI coding assistant",
  "accent": "#3b82f6",
  "binary": "mytool",
  "version": "1.0.0",
  "binaryDiscovery": {
    "commands": ["mytool"],
    "wellKnownPaths": [
      "/usr/local/bin/mytool",
      "/opt/homebrew/bin/mytool",
      "~/.local/bin/mytool"
    ]
  },
  "methods": {
    "build_launch_command": { "script": "build_launch_command.sh" },
    "build_resume_command": { "script": "build_resume_command.sh" },
    "list_recent_sessions": { "script": "list_recent_sessions.sh" },
    "hooks":                { "script": "hooks.sh" },
    "launcher_options":     { "static": "launcher_options.json" }
  }
}
```

### 2. Implement the minimum scripts

**`build_launch_command.sh`** -- starts a session:

```bash
#!/usr/bin/env bash
set -euo pipefail
echo '{"command": ["mytool"]}'
```

### 3. Stub the rest, validate, launch

Create minimal stubs for the other methods (see [Method Reference](#method-reference)), then:

```bash
chmod +x *.sh
./validate-adapter.sh ~/.atrium/adapters/mytool/
```

Restart atrium. Your adapter appears in the launcher if the binary is found.

---

## Adapter Structure

SDK v2 (the current shape — see the adapters in `adapters/` for canonical examples):

```
mytool/
  adapter.json                # Manifest (required)
  build_launch_command.sh     # Builds command to start a new session
  build_resume_command.sh     # Builds command to resume a session
  list_recent_sessions.sh     # Lists recent sessions for a working directory
  hooks.sh                    # Manages hook install/uninstall/status
  launcher_options.json       # Static JSON for launcher UI toggles
```

The manifest alone plus `build_launch_command.sh` is the minimum for a functional adapter; the rest are optional. Binary detection moved to the manifest's `binaryDiscovery` field in v2 (atrium walks `commands` on `PATH`, falls back to `wellKnownPaths`).

SDK v1 shipped additional scripts (`detect_binary.sh`, `detect_running.sh`, `extract_session_id.sh`, `check_auth.sh`). They are still accepted by the validator for legacy community adapters but no longer required — atrium's runtime drives the same behavior from the v2 manifest fields.

### Script Conventions

- Start with `#!/usr/bin/env bash` and `set -euo pipefail`
- Output exactly one JSON object to stdout; diagnostics go to stderr only
- Complete within 3 seconds (`list_recent_sessions`: 50ms)
- Must be executable (`chmod +x`)
- Runs without your shell profile; stdin is `/dev/null`

---

## Manifest Reference

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `sdkVersion` | integer | Yes | SDK version. `2` is current; `1` is still accepted for legacy adapters. |
| `name` | string | Yes | Machine identifier. Pattern: `^[a-z0-9-]+$` |
| `displayName` | string | Yes | Human-readable name for the UI |
| `description` | string | Yes | Short description |
| `accent` | string | Yes | Hex color (`#RRGGBB`) for UI theming |
| `binary` | string | Yes | CLI binary name (e.g. `claude`, `codex`) |
| `version` | string | Yes | Semver version of this adapter |
| `author` | string | No | Author name |
| `methods` | object | Yes | Map of method names to `{"script": "file.sh"}` or `{"static": "file.json"}` |
| `binaryDiscovery` | object | No (v2) | `{commands: [...], wellKnownPaths: [...]}` — replaces v1 `detect_binary.sh`. atrium walks `commands` on `PATH`, then the fallback paths. |
| `hooks` | object | No (v2) | Map of kebab-case event name → stable `atrium://` URI (e.g. `"session-start": "atrium://hooks/mytool/session-start"`). atrium exposes resolved URIs to `hooks.sh install` via `ATRIUM_HOOK_URI_*` env vars. |
| `skillInstallPath` | string | No (v2) | Absolute or `~`-prefixed path where atrium installs the adapter's `SKILL.md` (e.g. `~/.claude/skills/atrium/skill.md`). |
| `skillsDir` | string | No (v2) | Absolute or `~`-prefixed path that atrium **scans** for harness-installed skills (one `SKILL.md` per immediate subdirectory). See "skillsDir" section below. |
| `icon` | string | No (v2) | Filename of an SVG icon in the adapter directory (e.g. `icon.svg`), used for the launcher tile. |
| `sessionExtractor` | object | No (v2) | `{script, schemaVersion, supportsDepths}` — declares a script that extracts structured session summaries at `quick` / `standard` / `deep` depth. See `schemas/methods/`. |
| `hookEnvelopes` | object | No (v2) | Per-event payload-envelope dispatch (`sessionStartManifest`, `userPromptSubmit`, `preToolUse`, `postToolUse`) so atrium can deliver injected context in the tool's native hook-output shape. See [HOOK_ENVELOPE.md](HOOK_ENVELOPE.md). |

---

### `skillsDir` — harness-skill ingestion path

`skillsDir` declares the directory atrium walks at registry-view time to surface
the adapter's harness-installed skills. The scan is **read-only** — atrium
never writes here.

**Behavior:**

- atrium walks `<skillsDir>/<skill-name>/SKILL.md` recursively (depth-capped at
  2 to exclude nested `scripts/SKILL.md` bundled resources).
- Each discovered `SKILL.md` is indexed as a registry entry with
  `provenance = [harness:<adapter-name>]`. The skill name is the parent
  directory name (e.g. `~/.claude/skills/code-review/SKILL.md` → `code-review`).
- Per-skill failures (malformed YAML, missing description) don't fail the
  scan — entries surface with a warning badge per atrium's
  discovery-never-fails contract.
- **Default fallback:** if `skillsDir` is absent, atrium falls back to
  `parent(skillInstallPath)`. If both are absent, the adapter contributes zero
  harness-scope entries.
- **Tilde supported:** `~/.foo/skills` expands to `$HOME/.foo/skills` at
  runtime.

**Minimal example:**

```json
{
  "sdkVersion": 2,
  "name": "mytool",
  "displayName": "My Tool",
  "description": "My AI coding assistant",
  "accent": "#3b82f6",
  "binary": "mytool",
  "version": "1.0.0",
  "skillsDir": "~/.mytool/skills"
}
```

A skill at `~/.mytool/skills/code-review/SKILL.md` surfaces in atrium's Skills
view tagged `[harness:mytool]`.

---

## Method Reference

### Environment Variables

Set before every script execution:

| Variable | Description | Example |
|----------|-------------|---------|
| `ATRIUM_ADAPTER_DIR` | Absolute path to this adapter's directory | `~/.atrium/adapters/mytool` |
| `ATRIUM_DATA_DIR` | Absolute path to atrium's data directory | `~/.atrium` |
| `ATRIUM_HOOK_PORT` | Port of the local hook HTTP server | `17322` |
| `ATRIUM_SDK_VERSION` | SDK version the host app supports | `2` |

### Exit Codes

| Code | Meaning | Behavior |
|------|---------|----------|
| `0` | Success | Output parsed as JSON |
| `1` | Graceful failure | Treated as "not found" / "not available" |
| `2+` | Error | Logged to `~/.atrium/logs/` |

Prefer exit 0 with a null/empty JSON result over exit 1.

---

### detect_binary

Locates the tool's CLI binary.

**Args:** None | **Output:** `{"path": "/usr/local/bin/mytool"}` or `{"path": null}` | **Exit:** Always 0

---

### detect_running

Checks if the tool is running in a pane's process tree.

**Args:** `$1` = shell PID | **Output:** `{"running": true}` or `{"running": false}` | **Exit:** Always 0

Walk child processes of the given PID with `pgrep -P` and match on the binary name.

---

### extract_session_id

Extracts the active session ID from a running tool's process arguments.

**Args:** `$1` = shell PID | **Output:** `{"sessionId": "abc-123", "args": null}` or `{"sessionId": null}` | **Exit:** Always 0

The `args` field is reserved; set it to `null`.

---

### list_recent_sessions

Lists directly resumable, top-level sessions for a working directory, sorted by
actual `lastActive` descending. Subagent and other parented child-session
artifacts must not be returned; those belong under their parent session's task
or transcript UI, not in an interactive resume picker.

**Args:** `$1` = working directory (absolute path) | **Exit:** Always 0 (empty array if none)

**Output:** `{"sessions": [{"id": "abc", "name": "Fix auth bug", "cwd": "/path", "lastActive": "2025-06-15T10:30:00Z"}]}`

Each session: `id` (string), `name` (string or null), `cwd` (string), `lastActive` (ISO 8601 string).

**When the list can't be built** (a missing interpreter or tool, an unreadable store), still print `{"sessions": []}` and exit 0, and say why in one stderr line prefixed with the method name:

```
list_recent_sessions: no runnable Python 3 (tried python3, python, py -3)
```

atrium shows that reason — in the launcher's resume picker, `atrium adapter sessions`, and the iOS app — instead of reporting that the directory has no sessions. Only prefixed lines count when the script exits 0; any other stderr is treated as noise. A non-zero exit, timeout, or non-JSON output is reported too, using the prefixed line or else the last stderr line.

**Performance:** Called per visible pane. Must complete in under 50ms. Use batch operations (`stat` + `sort` + `jq -s`), never per-file subprocess loops.

---

### build_launch_command

Builds the command array to start a new session.

**Args:** `$1` = flags JSON | **Output:** `{"command": ["mytool", "--flag"]}` | **Exit:** 0 = success, 1 = cannot build

Flags JSON keys: `dangerouslySkipPermissions` (boolean), `worktreePath` (string or null), plus every `launcher_options` option `key` as a **top-level** field (e.g. `model`, `provider`, `effort`, `extraArgs`) — the script receives the frontend's raw top-level JSON, not a nested `extra` object.

---

### build_resume_command

Builds the command array to resume an existing session.

**Args:** `$1` = session ID, `$2` = flags JSON | **Output:** `{"command": ["mytool", "--resume", "id"]}` | **Exit:** 0 = success, 1 = cannot build

---

### check_auth

Checks whether the tool is authenticated.

**Args:** None | **Exit:** Always 0

**Output:** `{"authenticated": true}` or `{"authenticated": false, "message": "Run mytool auth to log in.", "command": "mytool auth login"}`

When `false`: `message` is shown in the UI, `command` is the CLI command to authenticate.

---

### hooks

Manages hook lifecycle for session awareness.

**Args:** `$1` = subcommand (`install`, `uninstall`, or `status`)

| Subcommand | Output | Exit |
|------------|--------|------|
| `install` | `{"subcommand": "install", "installed": true}` | 0 or 1 |
| `uninstall` | `{"subcommand": "uninstall", "uninstalled": true}` | 0 or 1 |
| `status` | `{"subcommand": "status", "installed": true/false}` | 0 |

Exit 2 for unknown subcommands. See [Hook Integration](#hook-integration) for implementation details.

---

### launcher_options

A static JSON file (not a script) defining toggle options in the launcher bar. atrium reads and caches it at adapter load — a `script` method is accepted by the manifest schema but is not executed, so the launcher would show no options.

```json
{
  "options": [{
    "key": "dangerouslySkipPermissions",
    "label": "Skip Permissions",
    "description": "Skip permission prompts (use with caution)",
    "type": "toggle",
    "default": false
  }]
}
```

Option `key` values map directly to the flags JSON passed to `build_launch_command` and `build_resume_command`.

`select` choices may be a bare string or `{value, label, efforts?}`. `efforts` is the per-model subset of the adapter's effort enum (Claude/Codex/Grok/Kimi); omit it to use the full effort list.

---

## Hook Integration

Hooks let atrium track session starts and ends inside an AI tool, powering pane header status and session tracking.

### How It Works

1. atrium runs a local HTTP server; port is written to `~/.atrium/hook-port`
2. `hooks.sh install` writes tool-specific config that POSTs to this server
3. When sessions start/end, the tool fires requests to atrium

### Endpoints

```
POST http://127.0.0.1:{port}/api/adapter/{adapter-name}/session-start
POST http://127.0.0.1:{port}/api/adapter/{adapter-name}/session-end
```

Content-Type: `application/json`. Payload is whatever the tool passes via stdin.

### Hook Command Template

Reads the port at execution time (survives atrium restarts):

```bash
PORT=$(cat ~/.atrium/hook-port 2>/dev/null) && [ -n "$PORT" ] && \
  curl -s -X POST http://127.0.0.1:$PORT/api/adapter/mytool/session-start \
  -H 'Content-Type: application/json' -d "$(cat)"
```

### Per-Tool Examples

**Claude Code** -- `hooks.sh` deep-merges entries into `~/.claude/settings.json` under `hooks.SessionStart` and `hooks.SessionEnd`, preserving non-atrium hooks. Uninstall removes only atrium entries. Atomic writes via temp file + `mv`.

**Codex** -- requires `codex_hooks = true` in `~/.codex/config.toml` plus hook definitions in `~/.codex/hooks.json` following the same `SessionStart`/`SessionEnd` structure.

### Writing Your Own

1. Identify how your tool supports hooks (config file, env var, plugin API)
2. Build a hook command that reads `~/.atrium/hook-port` and POSTs to the endpoint
3. `hooks.sh install` -- write hook config into tool's configuration
4. `hooks.sh uninstall` -- remove only atrium's hooks
5. `hooks.sh status` -- report whether hooks are installed
6. Use atomic writes to avoid corrupting config files

---

## Testing and Validation

```bash
./validate-adapter.sh ~/.atrium/adapters/mytool/
```

Checks performed:
- `adapter.json` exists and conforms to the manifest schema
- All referenced scripts exist and are executable
- Each script produces valid JSON with synthetic inputs
- Output matches the method's JSON schema
- Scripts complete within timeout

Clone this repo and run `./validate-adapter.sh adapters/claude-code/` for a reference run. CI validates automatically on every pull request.

---

## Usage output versions

Native usage parsers declare a positive integer `USAGE_OUTPUT_VERSION` in
`extract_session_usage.py`. Increase it only when existing files emit different
request keys, tokens, model/pricing identity, timestamps or attribution. Shared
runtime refactors, comments and diagnostics keep the same version. This release
supports version 1 only: higher versions are blocked until atrium can reconcile
previously stored rows and shared fork-family keys.

Invented fixtures pin normalized usage fields in
`tests/extractor/usage/semantic-output.json`. Re-record its version and SHA-256 together:

```bash
python3 scripts/usage-output-version.py record codex
python3 scripts/usage-output-version.py check codex
python3 tests/usage_output_version_test.py
python3 scripts/install-usage-hook.py
```

The validator runs both the previous full extractor and the current one, including
shared runtime, over the same current fixture corpus. Changed output requires a
version bump; a bump requires a differing fixture witness. A previous reader that
errors or skips a newly supported shape counts as different. Adding a fixture alone
requires no bump when both readers produce the same output. Paths, checkpoint timing
and diagnostics do not enter the usage hash. Never use real or sanitized transcripts.

CI and the tracked pre-commit guard enforce this. The guard checks a mirror of the
Git index, so unstaged code cannot validate a different staged extractor. Installing
the dispatcher preserves existing hooks; it refuses to overwrite a different
pre-commit hook. History lookup follows the last golden-changing commit, so a later
metadata-only commit cannot hide an unversioned semantic change.

## Publishing

1. Fork this repository
2. Add your adapter directory under `adapters/yourname/`
3. Run `./validate-adapter.sh adapters/yourname/`
4. Add your entry to `registry.json`:

```json
{
  "name": "yourname",
  "displayName": "Your Tool",
  "description": "Short description",
  "accent": "#hexcolor",
  "binary": "yourtool",
  "sdkVersion": 2,
  "platforms": ["macos"],
  "official": false,
  "version": "1.0.0",
  "minAppVersion": "1.0.0"
}
```

5. Open a pull request -- CI validates automatically

> **Keep versions in sync.** The `version` in `registry.json` must match `adapters/<name>/adapter.json`. atrium's update notice compares a user's installed `adapter.json` version against the `registry.json` version, and the bundled auto-update only re-copies an adapter when its version increases. Any change to an adapter's scripts or manifest must bump **both** files, or the change won't reach users.

### Maintainer publication

`main/registry.json` is the live production registry. Prepare content and its
generated release metadata on a branch, push that branch, and wait for its
`Validate Adapters` check to pass before advancing `main` to the same commit.
Branch protection requires that pre-publication check on the exact commit.

After rebasing, regenerate release metadata against the rebased content commit.
The generator rejects a source commit that is no longer an ancestor of `HEAD`,
preventing a local reflog from masking a commit GitHub cannot serve.

**Guidelines:** Self-contained, no deps beyond `jq` + POSIX. Bash, tested on macOS and Ubuntu. 3s timeout (50ms for `list_recent_sessions`). Atomic writes for config files. Never store credentials.

---

## Canonical assets (atrium-owned pushed content)

Beyond per-adapter configs, atrium ships **its own** files into every install: the
always-injected session context, the canonical agent skill, that skill's
references, and a few bundled synthesis-verb skills. Two manifests register what
gets pushed:

| Manifest | Owns | Installs to |
|----------|------|-------------|
| `canonical-assets.json` (repo root) | Every pushed file: the home context file, the atrium skill and its references, the bundled skills | `~/.atrium/<destName>`; the skill, its `references/` and sibling skill dirs at each adapter's `skillInstallPath` |
| `skills/atrium/skill-assets.json` | The atrium skill's reference names, for older atrium clients | `references/` beside each installed `SKILL.md` |

`canonical-assets.json` entries carry a `target`: `atrium-home` (needs `destName`),
`adapter-skill` (exactly one), `adapter-skill-reference` (needs `destName`) or
`bundled-skill` (needs `skillName`), and the file's `sha256`. CI (`validate.yml`)
fails the build if a listed `remotePath` doesn't exist on disk or a digest is stale
(`python3 tests/canonical-assets.py`).

**Delivery is launch + periodic, content-hash-gated.** atrium refreshes every
listed asset at app launch *and* on its update-check cadence, rewriting a file
only when its content actually differs. So long-running sessions pick up changes
without a relaunch, and **without any version bump**:

- **Editing** an already-listed file (`atrium-context.md`, `SKILL.md`, a
  reference, a bundled skill) → refresh its `sha256` in `canonical-assets.json`
  in the same commit. atrium refuses an asset whose bytes don't match its digest,
  and one stale digest skips the whole refresh with only a warning.
- **Adding / renaming / removing** a pushed file → you **must** update the right
  manifest (`canonical-assets.json` for global/bundled assets, `skill-assets.json`
  for skill references), or it silently never reaches users. This is the one
  allowlist gotcha — a new file on disk that no manifest lists is invisible to
  atrium.

---

## Available Adapters

| Name | Description | Binary | Status |
|------|-------------|--------|--------|
| [claude-code](adapters/claude-code/) | Anthropic's AI coding assistant | `claude` | Official |
| [codex](adapters/codex/) | OpenAI's AI coding assistant | `codex` | Official |
| [copilot](adapters/copilot/) | GitHub's terminal coding agent, with native ACP chat | `copilot` | Official |
| [antigravity](adapters/antigravity/) | Google's agent-first terminal CLI (successor to Gemini CLI) | `agy` | Official |
| [grok](adapters/grok/) | xAI's terminal coding agent | `grok` | Official |
| [kimi](adapters/kimi/) | Moonshot AI's terminal coding agent | `kimi` | Official |
| [opencode](adapters/opencode/) | Open-source AI coding agent built for the terminal | `opencode` | Official |
| [opencode2](adapters/opencode2/) | Open-source AI coding agent built for the terminal (OpenCode 2.x) | `opencode2` | Official |
| [pi](adapters/pi/) | Minimal terminal coding agent by Mario Zechner | `pi` | Official |
| [cursor-agent](adapters/cursor-agent/) | Cursor's agent CLI | `cursor-agent` | Official |
| [goose](adapters/goose/) | Block's open-source AI agent CLI (BYOK, OpenRouter and 20+ providers) | `goose` | Community |

---

Source-of-truth JSON schemas for the manifest and all method outputs live in `schemas/`. See [LICENSE](LICENSE) for license details.
