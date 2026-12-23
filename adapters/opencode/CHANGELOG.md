# OpenCode adapter changelog

## 0.9.6

- A command the safety check hasn't answered about in 4 seconds is refused, with the reason. It used to run after 2 seconds, so a busy computer switched the check off (ATR-6692).

## 0.9.5
- `check_update.sh`: do not advertise a 2.x major update (Homebrew Core, mise, or npm) to 1.x users (`opencode upgrade` on 1.x refuses Homebrew Core major upgrades, and mise would migrate to 2.x).
- `opencode-standalone.sh` and `hooks.sh status`: when an OpenCode 2.x binary is detected, report it plainly and point the user to the OpenCode 2 (`opencode2`) adapter instead of failing on removed flags.
- `normalize-hook-payload.sh`: accept OpenCode 2.x `path` (alongside `filePath`) and `patch` (alongside `apply_patch`) so users who upgraded `opencode` to 2.x outside atrium keep write attribution.

## 0.9.4
- The daily marker prune keeps a marker whose process is still alive, however old: a pane open for weeks stays confirmed. It drops only old markers of dead processes.

## 0.9.3
- `~\` expands only on Windows, so the guard's cwd matches the one the tool will use.

## 0.9.2
- On Windows, `~\` workdirs expand like `~/` before the command guard sees them (elsewhere `~\x` stays a literal relative name).
- The 2.x loaded marker is written only after every hook registered, so a failed registration never reads as guarded.
- `hooks.sh pane-guard`: one path lookup and one jq pass, no directory walk. The plugin prunes markers older than two weeks (at most once a day, when it loads).
- A degraded marker says the guard "failed open at least once" and keeps the first failure's time (`guardFirstFailedAt`). It stays degraded for the life of the process.
- Known limit: `pane-guard` confirms a pane with `kill -0 <pid>`, so a recycled process id can make a stale marker read as live until the pane's plugin writes its own.

## 0.9.1
- Guard fixes from review: absolute cwd, POSIX-quoted argv, no verdict memo, logged fail-open with a degraded marker; 2.x terminal panes launch with `--standalone`.

## 0.9.0
- Plugin ported to the OpenCode 2.x plugin API alongside 1.x; guard keyed on the command payload; loaded marker and `pane-guard`.
