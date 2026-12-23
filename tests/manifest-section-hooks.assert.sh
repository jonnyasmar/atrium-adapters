#!/usr/bin/env bash
# claude-code, codex and grok run one SessionStart hook per manifest section
# and name those sections in `manifestSections`. atrium puts a section where
# that list says a hook will ask for it, so a section declared but never asked
# for is lost to the session, and one asked for but not declared comes twice.
# An atrium whose CLI predates a section refuses it: that hook must then print
# nothing and still succeed.
#
# The director-rules hook also vouches that the director-asks one is installed
# beside it: atrium leaves part 2 to that hook only on its word, since a session
# can still be running the hooks of an older install. When a request for either
# part fails, its hook gives a director atrium's own pointer to those rules, and
# nobody else anything. Their limit outlasts the CLI's own 10 seconds, or the
# pointer would never print.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR:?}"' EXIT

fail() {
  echo "manifest-section-hooks: $*" >&2
  exit 1
}

# `resolve-manifest` as an atrium from before `director-asks` answers it.
cat > "$TEMP_DIR/older-atrium" <<'CLI'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  if [ "$1" = "--section" ]; then
    case "$2" in
      context|agent|director-rules|skills|projects) echo "[$2]"; exit 0 ;;
      *) echo "error: invalid value '$2' for '--section'" >&2; exit 2 ;;
    esac
  fi
  shift
done
CLI
chmod +x "$TEMP_DIR/older-atrium"

# The sections whose call says the director-asks hook is installed.
cat > "$TEMP_DIR/current-atrium" <<'CLI'
#!/usr/bin/env bash
[ "${ATRIUM_DIRECTOR_ASKS_HOOK:-}" = 1 ] || exit 0
while [ $# -gt 0 ]; do
  [ "$1" != "--section" ] || echo "$2"
  shift
done
CLI
chmod +x "$TEMP_DIR/current-atrium"

# An atrium too busy to answer, as its CLI ends then.
printf '#!/usr/bin/env bash\nexit 1\n' > "$TEMP_DIR/busy-atrium"
printf '#!/usr/bin/env bash\nexit 2\n' > "$TEMP_DIR/refusing-atrium"
chmod +x "$TEMP_DIR/busy-atrium" "$TEMP_DIR/refusing-atrium"
ASKS_POINTER="The rest of these rules (asking the owner, briefing work and accepting it) doesn't load in this session. Before your first ask, hand-off or acceptance, read it with \`atrium hq rules\`."
RULES_POINTER="atrium has rules for you that don't fit beside your instructions in this session's hooks. Before your first reply, read them with \`atrium hq rules\`, and follow them."

for spec in \
  "claude-code:.claude/settings.json" \
  "codex:.codex/hooks.json" \
  "grok:.grok/hooks/atrium-grok.json"; do
  adapter="${spec%%:*}"
  home="$TEMP_DIR/$adapter"
  mkdir -p "$home"
  env -i PATH="$PATH" HOME="$home" ATRIUM_DATA_DIR="$home/.atrium" \
    bash "$ROOT/adapters/$adapter/hooks.sh" install >/dev/null \
    || fail "$adapter: install failed"

  jq -r '.hooks.SessionStart[].hooks[].command | select(contains("skills resolve-manifest"))' \
    "$home/${spec#*:}" > "$TEMP_DIR/commands"
  # director-asks stays out of `manifestSections`: an atrium whose schema
  # predates it would refuse to install the adapter. Its hook is vouched for.
  asked="$(sed -E 's/.* --section ([a-z-]+) .*/\1/' "$TEMP_DIR/commands")"
  grep -qx director-asks <<<"$asked" || fail "$adapter has no director-asks hook"
  asked="$(grep -vx director-asks <<<"$asked")"
  declared="$(jq -r '.manifestSections[]' "$ROOT/adapters/$adapter/adapter.json")"
  [ "$asked" = "$declared" ] \
    || fail "$adapter declares [${declared//$'\n'/ }] but its hooks ask for [${asked//$'\n'/ }]"

  read_by_older="" vouching=""
  while IFS= read -r command; do
    said="$(env -i PATH="$PATH" HOME="$home" ATRIUM=1 ATRIUM_PANE_ID=pane \
      ATRIUM_CLI_PATH="$TEMP_DIR/older-atrium" bash -c "$command" 2>&1)" \
      || fail "$adapter: a hook failed on an older atrium: $command"
    read_by_older+="$said"
    vouching+="$(env -i PATH="$PATH" HOME="$home" ATRIUM=1 ATRIUM_PANE_ID=pane \
      ATRIUM_CLI_PATH="$TEMP_DIR/current-atrium" bash -c "$command")"
  done < "$TEMP_DIR/commands"
  [ "$read_by_older" = "[context][agent][director-rules][skills][projects]" ] \
    || fail "$adapter: an older atrium's session reads $read_by_older"
  [ "$vouching" = "director-rules" ] \
    || fail "$adapter: the director-asks hook is vouched for by [$vouching]"

  mkdir -p "$home/.atrium/adapters"
  cp -R "$ROOT/adapters/shared" "$ROOT/adapters/$adapter" "$home/.atrium/adapters/"
  for role in director staff; do
    mkdir -p "$home/.atrium/agents/$role"
    printf -- '---\nname: x\nmetadata:\n  atrium-role: %s\n---\n' "$role" > "$home/.atrium/agents/$role/agent.md"
  done
  # <agent> <atrium that answers> <command…>
  reads() {
    env -i PATH="$PATH" HOME="$home" ATRIUM=1 ATRIUM_PANE_ID=pane ATRIUM_AGENT_SLUG="$1" \
      ATRIUM_DATA_DIR="$home/.atrium" ATRIUM_CLI_PATH="$TEMP_DIR/$2" "${@:3}" 2>&1
  }
  forms=(inline)
  [ ! -f "$ROOT/adapters/$adapter/atrium-runtime-hook.sh" ] || forms+=(windows)
  for section in director-rules director-asks; do
    inline="$(grep -- "--section $section" "$TEMP_DIR/commands")"
    pointer="$ASKS_POINTER"; [ "$section" = director-asks ] || pointer="$RULES_POINTER"
    for form in "${forms[@]}"; do
      if [ "$form" = inline ]; then run=(sh -c "$inline"); else
        run=(bash "$ROOT/adapters/$adapter/atrium-runtime-hook.sh" manifest "$section"); fi
      said="$(reads director busy-atrium "${run[@]}")" || fail "$adapter $form: the $section hook failed on a busy atrium"
      [ "$adapter" != grok ] || said="$(jq -r 'select(.hookSpecificOutput.hookEventName == "SessionStart").hookSpecificOutput.additionalContext' <<<"$said")"
      [ "$said" = "$pointer" ] || fail "$adapter $form: a director whose $section failed reads [$said]"
      for quiet in "staff busy-atrium" "missing busy-atrium" " busy-atrium" "director refusing-atrium"; do
        said="$(reads "${quiet% *}" "${quiet##* }" "${run[@]}")" || fail "$adapter $form: the $section hook failed for [$quiet]"
        [ -z "$said" ] || fail "$adapter $form: $section for [$quiet] reads [$said]"
      done
    done
    limit="$(jq --arg s "--section $section" '.hooks.SessionStart[].hooks[] | select(.command | contains($s)).timeout' "$home/${spec#*:}")"
    [ "$limit" -ge 12 ] || fail "$adapter: the $section hook is stopped after $limit seconds"
  done
done

echo "manifest-section-hooks: ok"
