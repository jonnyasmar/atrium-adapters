#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR:?}"' EXIT
mkdir -p "$TEMP_DIR/home" "$TEMP_DIR/bin" "$TEMP_DIR/data"
HOME="$TEMP_DIR/home" bash "$ROOT/adapters/claude-code/hooks.sh" install >/dev/null
ENTRIES="$(jq -c '.hooks.SessionStart[] | select(.hooks[].command | contains("memory notebook --context"))' "$TEMP_DIR/home/.claude/settings.json")"
COMMANDS="$(jq -r '.hooks[].command' <<< "$ENTRIES")"
[ "$(printf '%s\n' "$COMMANDS" | wc -l | tr -d ' ')" = 3 ]
# A resumed conversation still holds the notebook its start was handed.
[ "$(jq -r '.matcher' <<< "$ENTRIES" | sort -u)" = "startup|compact|clear" ]
cat > "$TEMP_DIR/bin/atrium-new" <<'STUB'
#!/usr/bin/env bash
printf '%s;' "$*"
STUB
# An atrium from before the parts: it knows only the whole notebook.
cat > "$TEMP_DIR/bin/atrium-old" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "memory notebook --context" ] || exit 2
printf 'whole;'
STUB
# One that knows the parts, and fails for the reason its status says.
cat > "$TEMP_DIR/bin/atrium-failing" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "memory notebook --context" ] || exit 1
printf 'whole;'
STUB
chmod +x "$TEMP_DIR/bin/atrium-new" "$TEMP_DIR/bin/atrium-old" "$TEMP_DIR/bin/atrium-failing"
run_hooks() {
  while IFS= read -r command; do
    ATRIUM="$2" ATRIUM_CLI_PATH="$TEMP_DIR/bin/$1" bash -c "$command"
  done <<< "$COMMANDS"
  for part in 1 2 3; do
    ATRIUM="$2" ATRIUM_CLI_PATH="$TEMP_DIR/bin/$1" \
      bash "$ROOT/adapters/claude-code/atrium-runtime-hook.sh" notebook "$part"
  done
}
PARTS="$(for part in 1 2 3; do printf 'memory notebook --context --part %s --of 3;' "$part"; done)"
[ "$(run_hooks atrium-new 1)" = "$PARTS$PARTS" ]
[ "$(run_hooks atrium-old 1)" = "whole;whole;" ]
[ -z "$(run_hooks atrium-failing 1)" ]
[ -z "$(run_hooks atrium-new "")" ]
printf '12345' > "$TEMP_DIR/data/hook-port"
cat > "$TEMP_DIR/bin/curl" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  if [ "$1" = --data-binary ]; then
    shift
    printf '%s' "$1" > "$PAYLOAD_FILE"
  fi
  shift
done
printf '{"atriumContext":"Ambient only"}'
STUB
chmod +x "$TEMP_DIR/bin/curl"
RESULT="$(printf '{"source":"startup"}' | PATH="$TEMP_DIR/bin:$PATH" ATRIUM=1 ATRIUM_DATA_DIR="$TEMP_DIR/data" PAYLOAD_FILE="$TEMP_DIR/payload" bash "$ROOT/adapters/claude-code/inject-context.sh" session-start)"
[ "$RESULT" = "Ambient only" ]
jq -e '.atriumNotebookHook == true and .source == "startup"' "$TEMP_DIR/payload" >/dev/null
printf 'Notebook hook installation and ambient split marker passed\n'
