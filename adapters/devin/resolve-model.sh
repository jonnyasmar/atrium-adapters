#!/usr/bin/env bash
# Sourced by the terminal command builders.
#
# A profile's model means in a terminal what it means in chat, instead of what
# Devin's own alias table says (there `opus` is Opus 5): see resolve-model.jq.
# `devin --model` has no effort flag, so the effort picks the family's variant,
# and an unset effort means medium, as in chat: Devin's own default for a family
# is not the same on both surfaces.
#
# A terminal cannot yet show a builder's notice or reason. Devin's header names
# the model it runs; a model that cannot be resolved fails the builder.

DEVIN_ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# devin_resolve_model <flags-json>: sets FLAGS, with `model` replaced by the id
# to launch. Names and ids come from `devin models list`, read through the
# executable or wrapper the pane runs.
devin_resolve_model() {
  local model effort list result
  local -a devin
  FLAGS="$1"
  model="$(jq -r '.model // "" | strings' <<<"$FLAGS")"
  effort="$(jq -r '.effort // "" | strings' <<<"$FLAGS")"
  if [[ -z "$model" ]]; then
    [[ -z "$effort" ]] && return 0
    printf 'devin: effort "%s" needs a model in a terminal; pick one\n' "$effort" >&2
    return 1
  fi
  if [[ -n "${ATRIUM_COMMAND_OVERRIDE:-}" ]]; then
    read -r -a devin <<<"$ATRIUM_COMMAND_OVERRIDE"
    devin[0]="${devin[0]/#\~\//$HOME/}"
  else
    devin=("$(command -v devin || printf '%s' "$HOME/.local/bin/devin")")
  fi
  if ! list="$("${devin[@]}" models list --format json)" \
    || ! result="$(jq -c --arg model "$model" --arg effort "$effort" \
      -f "$DEVIN_ADAPTER_DIR/resolve-model.jq" <<<"$list")"; then
    printf 'devin: cannot list models, so "%s" cannot be resolved\n' "$model" >&2
    return 1
  fi
  if jq -e 'has("error")' <<<"$result" >/dev/null; then
    jq -r .error <<<"$result" >&2
    return 1
  fi
  FLAGS="$(jq -c --argjson result "$result" '.model = $result.model' <<<"$FLAGS")"
}
