#!/usr/bin/env bash
# opencode-standalone.sh — exec `opencode`, adding --standalone on OpenCode 2.x.
#
# 2.x terminal panes otherwise share ONE per-user `opencode serve --service`,
# which loads the atrium plugin once, with the ATRIUM_PANE_ID, cwd and env of
# whichever pane started it: every other pane's activity, context, guard
# context and loaded marker would belong to that pane. --standalone gives each
# pane a private server. 1.x has no such flag (and no shared service), so it is
# added only when `opencode --version` reports a major version of 2 or more.

set -euo pipefail

version="$(opencode --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
major="${version%%.*}"
if [ -n "$major" ] && [ "$major" -ge 2 ] 2>/dev/null; then
  exec opencode --standalone "$@"
fi
exec opencode "$@"
