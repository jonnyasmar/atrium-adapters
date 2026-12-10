# Changelog

## 0.1.0

Initial OpenCode 2.x (`@opencode/cli`) adapter alongside the 1.x `opencode` adapter.

- Opt-in upgrade install command replaces an existing OpenCode 1.x install in place (npm `opencode-ai`, Homebrew Core / `anomalyco/tap`, mise, or standalone `opencode upgrade --major`), verifies the upgrade reached 2.x, creates a `~/.opencode/bin/opencode2` wrapper script when the package manager ships only `opencode` (never overwriting an existing regular file), and performs a fresh `@opencode/cli` install when no 1.x is present.
- Launches via the `opencode2` shim with `--standalone` so each terminal pane runs its own private server instead of sharing `opencode serve --service`.
- Configures terminal launch model, reasoning variant (`model#variant`), default agent, and OpenCode 2.x feature flags (Code Mode `full_codemode` / `codemode_repl` / `codemode_agents`, `todo`, `sqlite_fts`, `compaction_jobs`) via `OPENCODE_CONFIG_CONTENT` instead of the removed root `--model` / `--agent` flags.
- Supports ACP `session/set_config_option` (`model`, `effort`, `mode` including Plan Mode) and Google AI Ultra (`google-ai-plan/*`) models.
- Installs the dual V1/V2 atrium plugin as a directory (`~/.config/opencode/plugins/atrium/{index.js,package.json}`) auto-discovered by OpenCode 2.x without touching shared `opencode.json` (avoiding double-loading in OpenCode 1.x).
- Normalizes 2.x tool payload renames (`apply_patch` -> `patch`, `filePath` -> `path`).
- Lists and extracts sessions directly from OpenCode 2.x's SQLite store (`session_v2`, `session_message`, `session_part`) in read-only mode; usage extraction reads V2 tables only (`session_v2` / `session_message`).
