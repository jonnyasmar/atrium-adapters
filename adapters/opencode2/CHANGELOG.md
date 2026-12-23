# Changelog

## 0.1.4

- A command the safety check hasn't answered about in 4 seconds is refused, with the reason. It used to run after 2 seconds, so a busy computer switched the check off (ATR-6692).

## 0.1.3

- The plugin's `shell.create.before` hook restores the user's real `XDG_STATE_HOME` (from `ATRIUM_OC2_REAL_XDG_STATE_HOME`, `~/.local/state` when it was unset) in the env of tools the agent runs, so the launcher's private state dir no longer leaks to children. `launch_test.py` now pins the per-model `efforts` arrays.

## 0.1.2

- The private state home is now per launch (`mktemp -d`, 0700, pid-stamped, dead-pid dirs pruned) so concurrent and nested launches never wipe each other, and holds only copies of `model.json` and `kv.json`: nothing is symlinked, so the TUI can no longer append to or delete the user's real prompt history or media. The real `XDG_STATE_HOME` rides in `ATRIUM_OC2_REAL_XDG_STATE_HOME`. An inline `--atrium-model provider/model#variant` now overrides the remembered variant too. Known limit: tools the agent spawns inherit the private `XDG_STATE_HOME` (ATR-4137).

## 0.1.1

- The requested launch effort now beats OpenCode's remembered per-model variant. The TUI reads `~/.local/state/opencode/model.json` ahead of `OPENCODE_CONFIG_CONTENT`, so `opencode2-launch.sh` runs it with a private `XDG_STATE_HOME` whose `model.json` is a copy with `variant[model]` set to the effort (other state entries are symlinked; the user's file is never edited).

## 0.1.0

Initial OpenCode 2.x (`@opencode/cli`) adapter alongside the 1.x `opencode` adapter.

- Opt-in upgrade install command replaces an existing OpenCode 1.x install in place (npm `opencode-ai`, Homebrew Core / `anomalyco/tap`, mise, or standalone `opencode upgrade --major`), verifies the upgrade reached 2.x, creates a `~/.opencode/bin/opencode2` wrapper script when the package manager ships only `opencode` (never overwriting an existing regular file), and performs a fresh `@opencode/cli` install when no 1.x is present.
- Launches via the `opencode2` shim with `--standalone` so each terminal pane runs its own private server instead of sharing `opencode serve --service`.
- Configures terminal launch model, reasoning variant (`model#variant`), default agent, and OpenCode 2.x feature flags (Code Mode `full_codemode` / `codemode_repl` / `codemode_agents`, `todo`, `sqlite_fts`, `compaction_jobs`) via `OPENCODE_CONFIG_CONTENT` instead of the removed root `--model` / `--agent` flags.
- Supports ACP `session/set_config_option` (`model`, `effort`, `mode` including Plan Mode) and Google AI Ultra (`google-ai-plan/*`) models.
- Installs the dual V1/V2 atrium plugin as a directory (`~/.config/opencode/plugins/atrium/{index.js,package.json}`) auto-discovered by OpenCode 2.x without touching shared `opencode.json` (avoiding double-loading in OpenCode 1.x).
- Normalizes 2.x tool payload renames (`apply_patch` -> `patch`, `filePath` -> `path`).
- Lists and extracts sessions directly from OpenCode 2.x's SQLite store (`session_v2`, `session_message`, `session_part`) in read-only mode; usage extraction reads V2 tables only (`session_v2` / `session_message`).
