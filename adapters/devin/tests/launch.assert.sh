#!/usr/bin/env bash
# The terminal builders against the cases shared with atrium's chat resolver, and
# against the executable they read the model list from.
set -euo pipefail

ADAPTER="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CASES="$ADAPTER/tests/devinModels.json"
# atrium runs the same file through its chat resolver
# (sidecars/chat-runtime/src/transports/fixtures/devinModels.json). Change both
# copies and both pins.
SHARED_SHA256="3114a505d51ff9ee61da40ec700cc96962ea95fca67c4a53733469991e8d5067"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT

cat >"$TMP/devin" <<'FAKE'
#!/usr/bin/env bash
here="$(dirname "$0")"
printf '%s %s\n' "$(basename "$0")" "$*" >>"$here/lookups"
jq -c '{families}' "$here/cases.json"
FAKE
chmod +x "$TMP/devin"
cp "$TMP/devin" "$TMP/wrapper"
cp "$CASES" "$TMP/cases.json"

failed=0
fail() {
  printf '[FAIL] %s\n' "$*"
  failed=1
}
expect() { # <what> <expected> <actual>
  [[ "$2" == "$3" ]] || fail "$1: expected $2, got $3"
}
build() { # <script> <args...>: the command, or "fails" with the reason kept
  : >"$TMP/lookups"
  local out
  if out="$(PATH="$TMP:$PATH" bash "$ADAPTER/$1" "${@:2}" 2>"$TMP/reason")"; then
    jq -c .command <<<"$out"
  else
    printf 'fails\n'
  fi
}

digest="$( (command -v sha256sum >/dev/null && sha256sum "$CASES" || shasum -a 256 "$CASES") | cut -d' ' -f1)"
expect "shared cases digest" "$SHARED_SHA256" "$digest"

# Each case runs the same model as chat on launch and resume. Chat's notice is
# deferred here: the builder prints only the command.
count=0
while IFS= read -r case; do
  count=$((count + 1))
  flags="$(jq -c '{model, effort: (.effort // "")}' <<<"$case")"
  expect "notice $flags" deferred "$(jq -r .notice.terminal <<<"$case")"
  launch="$(jq -c 'if .runs then ["devin","--model",.runs.variant] else "fails" end' <<<"$case")"
  resume="$(jq -c 'if .runs then ["devin","--resume","s1","--model",.runs.variant] else "fails" end' <<<"$case")"
  [[ "$launch" != '"fails"' ]] || launch=fails resume=fails
  reason="$(jq -r '{ambiguous: "matches more than one model", none: "matches no model",
    effort: "has no effort"}[.error // ""] // ""' <<<"$case")"
  expect "launch $flags" "$launch" "$(build build_launch_command.sh "$flags")"
  [[ -z "$reason" ]] || grep -Fq "$reason" "$TMP/reason" || fail "launch $flags: no '$reason'"
  expect "resume $flags" "$resume" "$(build build_resume_command.sh s1 "$flags")"
  [[ -z "$reason" ]] || grep -Fq "$reason" "$TMP/reason" || fail "resume $flags: no '$reason'"
done < <(jq -c '.cases[]' "$CASES")
[[ $count -gt 0 ]] || fail "no cases ran"

expect "effort without a model" fails "$(build build_launch_command.sh '{"effort":"high"}')"
expect "no model" '["devin"]' "$(build build_launch_command.sh '{}')"
expect "resume without a model" '["devin","--resume","s1"]' "$(build build_resume_command.sh s1 '{}')"
expect "no list read without a model" "" "$(cat "$TMP/lookups")"

# The user's executable or wrapper answers the lookup, never PATH's devin. The
# command still starts with `devin`, which atrium swaps for the override.
flags='{"model":"claude-opus-5.5","effort":"high"}'
for override in "$TMP/wrapper" "$TMP/wrapper --account work" "wrapper --account work"; do
  command="$(ATRIUM_COMMAND_OVERRIDE="$override" build build_launch_command.sh "$flags")"
  expect "$override command" '["devin","--model","claude-opus-5-5-high"]' "$command"
  ATRIUM_COMMAND_OVERRIDE="$override" build build_resume_command.sh s1 "$flags" >/dev/null
  read -r -a words <<<"$override"
  expect "$override lookup" "wrapper ${words[*]:1}${words[1]:+ }models list --format json" "$(cat "$TMP/lookups")"
done
expect "tilde override" '["devin","--model","claude-opus-5-5-high"]' \
  "$(HOME="$TMP" ATRIUM_COMMAND_OVERRIDE='~/wrapper' build build_launch_command.sh "$flags")"
expect "missing override" fails \
  "$(ATRIUM_COMMAND_OVERRIDE="$TMP/gone" build build_launch_command.sh "$flags")"

[[ $failed == 0 ]] && printf '[PASS] devin terminal models (%s shared cases)\n' "$count"
exit $failed
