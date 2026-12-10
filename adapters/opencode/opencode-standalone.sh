#!/usr/bin/env bash
# opencode-standalone.sh — exec `opencode` (1.x), or report plainly and point
# the user to the OpenCode 2 (`opencode2`) adapter when a 2.x binary is found.
#
# OpenCode 2.x removed the root `--model` and `--agent` flags that this 1.x
# adapter passes (exiting 1 with `Unrecognized flag`). Instead of letting 2.x
# fail cryptically, detect major >= 2 up front and tell the user to switch to
# the OpenCode 2 adapter.

set -euo pipefail

version="$(OPENCODE_DISABLE_AUTOUPDATE=1 opencode --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
major="${version%%.*}"
if [ -n "$major" ] && [ "$major" -ge 2 ] 2>/dev/null; then
  echo "atrium: detected OpenCode ${version} (2.x), which is incompatible with the OpenCode 1 adapter." >&2
  echo "atrium: switch to the 'OpenCode 2' (opencode2) adapter instead." >&2
  exit 1
fi
exec opencode "$@"
