#!/usr/bin/env bash
# director-rules-pointer.sh <adapter> <section> <status> — what a director reads
# when a hook for its rules gets no answer: the lines atrium itself uses when a
# part can't load (`RULES_POINTER` and `ASKS_POINTER`, director_rules.rs). Runs
# only once that hook has failed.
#
# Nothing for anyone but a director, nor on status 2: an atrium that doesn't
# know a section refuses it, and puts those rules in another one.
[ "${3:-2}" != 2 ] && [ -n "${ATRIUM_AGENT_SLUG:-}" ] || exit 0
grep -qs '^ *atrium-role: .\{0,1\}director.\{0,1\}$' \
  "${ATRIUM_DATA_DIR:-$HOME/.atrium}/agents/$ATRIUM_AGENT_SLUG/agent.md" || exit 0
case "${2:-}" in
  director-rules) pointer='atrium has rules for you that don'\''t fit beside your instructions in this session'\''s hooks. Before your first reply, read them with `atrium hq rules`, and follow them.' ;;
  director-asks) pointer='The rest of these rules (asking the owner, briefing work and accepting it) doesn'\''t load in this session. Before your first ask, hand-off or acceptance, read it with `atrium hq rules`.' ;;
  *) exit 0 ;;
esac
case "${1:-}" in
  grok) printf '{"hookSpecificOutput":{"additionalContext":"%s","hookEventName":"SessionStart"}}\n' "$pointer" ;;
  *) printf '%s\n' "$pointer" ;;
esac
