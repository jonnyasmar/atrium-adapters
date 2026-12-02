# OpenCode adapter changelog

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
