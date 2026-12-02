#!/usr/bin/env bash
set -euo pipefail

ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

jq -e '
  .chatTransport.kind == "acp"
  and .chatTransport.args == ["acp"]
  and (.chatTransport.extraArgs | index("--disable-auto-update") != null)
  and .chatTransport.capabilities.resume == true
  and .chatTransport.capabilities.planMode == true
  and .chatTransport.capabilities.permissionCallback == true
  and .chatTransport.capabilities.imageInput == true
  and .chatTransport.capabilities.setModel == true
  and .methods.check_update.script == "check_update.sh"
  and .icon == "icon.svg"
  and .skillInstallPath == "~/.cursor/skills/atrium/SKILL.md"
  and (.version | test("^[0-9]+[.][0-9]+[.][0-9]+$"))
' "$ADAPTER_DIR/adapter.json" >/dev/null

registry_version="$(jq -r '.adapters[] | select(.name == "cursor-agent") | .version' \
  "$ADAPTER_DIR/../../registry.json")"
[[ "$(jq -r .version "$ADAPTER_DIR/adapter.json")" == "$registry_version" ]] || {
  echo "install.assert: adapter.json version differs from registry.json ($registry_version)" >&2
  exit 1
}

# The sessionStart hooks request the context, agent and skills sections, and
# every section adapter.json declares in manifestSections: atrium sends a
# declared section only to its own hook, so one declared without a hook
# would reach nobody. cursor-agent declares none: it can't host a director,
# so a delegated run's staff rules ride the agent section.
requested="$(jq -r '
  [.hooks.sessionStart[]?.command // ""
   | select(test("skills resolve-manifest"))
   | capture("--section (?<section>[a-z-]+)$").section]
  | join(",")
' "$HOME/.cursor/hooks.json")"
declared="$(jq -r '(.manifestSections // []) | join(",")' "$ADAPTER_DIR/adapter.json")"
missing="$(jq -rn --arg requested "$requested" --arg declared "$declared" '
  ($requested | split(",")) as $have
  | [$declared | split(",")[] | . as $section | select($section != "" and (($have | index($section)) == null))]
  | join(",")
')"
[[ "$requested" == "context,agent,skills" && -z "$missing" ]] || {
  echo "install.assert: sessionStart requests [$requested]; declared without a hook: [$missing]" >&2
  exit 1
}

[[ -f "$ADAPTER_DIR/icon.svg" ]] || {
  echo "install.assert: missing icon.svg" >&2
  exit 1
}
[[ -x "$ADAPTER_DIR/check_update.sh" ]] || {
  echo "install.assert: check_update.sh not executable" >&2
  exit 1
}

launch_yolo="$("$ADAPTER_DIR/build_launch_command.sh" \
  '{"yolo":true,"model":"claude-opus-5-high","trust":true}')"
jq -e '
  .command[0] == "cursor-agent"
  and (.command | index("--disable-auto-update") != null)
  and (.command | index("--force") != null)
  and (.command | index("--trust") != null)
  and (.command | index("claude-opus-5-high") != null)
' <<<"$launch_yolo" >/dev/null

launch_auto="$("$ADAPTER_DIR/build_launch_command.sh" '{"autoReview":true}')"
jq -e '
  (.command | index("--auto-review") != null)
  and (.command | index("--force") == null)
' <<<"$launch_auto" >/dev/null

# yolo wins over auto-review
launch_both="$("$ADAPTER_DIR/build_launch_command.sh" '{"yolo":true,"autoReview":true}')"
jq -e '
  (.command | index("--force") != null)
  and (.command | index("--auto-review") == null)
' <<<"$launch_both" >/dev/null

launch_plan="$("$ADAPTER_DIR/build_launch_command.sh" '{"plan":true,"sandbox":"enabled"}')"
jq -e '
  (.command | index("--plan") != null)
  and (.command | index("--sandbox") != null)
  and (.command | index("enabled") != null)
' <<<"$launch_plan" >/dev/null

resume="$("$ADAPTER_DIR/build_resume_command.sh" \
  'chat-abc' '{"yolo":true,"plan":true,"model":"composer-2.5","extraArgs":"--foo bar"}')"
jq -e '
  .command[0] == "cursor-agent"
  and (.command | index("--disable-auto-update") != null)
  and (.command | index("--force") != null)
  and (.command | index("--plan") != null)
  and (.command | index("--model") != null)
  and (.command | index("--resume") != null)
  and (.command[-1] == "chat-abc")
' <<<"$resume" >/dev/null

jq -e '
  .options
  | (map(select(.key == "yolo" and .type == "toggle" and (.label | contains("👮")))) | length == 1)
    and (map(select(.key == "autoReview" and .type == "toggle")) | length == 1)
    and (map(select(.key == "plan" and .type == "toggle")) | length == 1)
    and (map(select(.key == "model" and .type == "select" and (.choices | length >= 20))) | length == 1)
    and ([.[] | select(.key == "model") | .choices[].value] | index("claude-opus-5-high") != null)
    and ([.[] | select(.key == "model") | .choices[].value] | index("grok-4.3") == null)
    and ([.[] | select(.key == "model") | .choices[].value] | index("cursor-grok-4.6-high") != null)
' "$ADAPTER_DIR/launcher_options.json" >/dev/null

# Catalog snapshot of `cursor-agent models`: default auto, Opus 5.5 effort
# ladder present, retired ids gone, and every "-fast" id after all non-fast.
jq -e '
  (.options | map(select(.key == "model")) | .[0]) as $m
  | ($m.choices | map(.value)) as $v
  | $m.default == "auto"
    and $v[0] == "auto"
    and (["claude-opus-5-5-low","claude-opus-5-5-medium","claude-opus-5-5-high","claude-opus-5-5-xhigh","claude-opus-5-5-max","claude-sonnet-5-xhigh","grok-4.7-high","gpt-5.6-sol-high","gpt-5.6-sol-xhigh","gpt-5.6-luna-high","composer-2.5"] - $v | length == 0)
    and ($v | index("gemini-3.6-flash-high") == null)
    and (($v | map(endswith("-fast"))) as $f | ($f | index(true)) as $first | ($f[$first:] | all))
' "$ADAPTER_DIR/launcher_options.json" >/dev/null

echo "install.assert: cursor-agent ok"
