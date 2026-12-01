# `devin models list --format json` in, {model} (the --model value) or {error}
# out, for the requested $model and $effort ("" when none). The rule and its
# results are atrium's chat resolver's (sidecars/chat-runtime acpModelNames.ts,
# acpEffort.ts); tests/devinModels.json holds both to it.

def efforts: ["none", "minimal", "low", "medium", "high", "xhigh", "max"];
def ranks: ["off", "none", "auto", "minimal", "low", "medium", "high", "xhigh",
  "max", "ultra", "ultracode"];
def effort_suffix: "-(none|minimal|low|medium|high|xhigh|max)$";
# A fusion pairing names its main model's effort in the middle.
def fusion_slot: "-(?<effort>none|minimal|low|medium|high|xhigh|max)(?=-sidekick-)";
def fusion_stem: sub(fusion_slot; "");

# A variant's effort and what else sets it apart (Fast, 1M, Thinking), read from
# its label: "GPT-6.2 Astra High Thinking Fast", "GLM-5.2 No Thinking 1M".
def facts($family):
  (.label | ascii_downcase | ltrimstr($family.family_label | ascii_downcase)
    | sub(" no thinking"; " none") | [splits(" +") | select(. != "")]) as $words
  | (if ($words[0] // "") | IN(efforts[]) then $words[0] else null end) as $effort
  | (if $effort then $words[1:] else $words end
    | if $effort and .[0] == "thinking" then .[1:] else . end) as $rest
  | {uid: .model_uid, effort: $effort, extra: ($rest | join(" ")),
     speed: any($rest[]; IN("fast", "ultrafast"))};

def refusal($why; $ids):
  {error: "devin cannot run the requested model \"\($model)\": \($why). Set the model to one of these ids: \($ids[:12] | join(", "))\(if ($ids | length) > 12 then " (+\(($ids | length) - 12) more in `devin models list`)" else "" end)."};
def ambiguous($ids): refusal("it matches more than one model"; $ids);
# The level chat would pick for $running: itself, else max for xhigh, else the
# nearest ranked one, upward on a tie. Null for an effort with no rank.
def level($running):
  . as $levels
  | first($levels[] | select(.effort == $running))
    // (if $running == "xhigh" then first($levels[] | select(.effort == "max")) else empty end)
    // ((ranks | index([$running])) as $rank
      | if $rank == null then null
        else $levels
          | map(. + {rank: (.effort as $e | ranks | index([$e]))})
          | min_by([((.rank - $rank) | fabs), -.rank])
        end);

.families as $families
| ($model | ascii_downcase) as $wanted
| [$families[] | select(.slug != "fusion")] as $plain
| [$families[] | select(.slug == "fusion") | .variants[]
    | select(.label | test("Fast") | not) | .model_uid] as $pairings
# A variant set apart by more than its effort (1M, Thinking), by its own id.
| (first($plain[] as $family | $family.variants[] | select(.model_uid == $model)
      | facts($family) as $v
      | select(($v.speed | not) and $v.extra != ""
          and ($model | test("-(none|minimal|low|medium|high|xhigh|max)(-|$)") | not))
      | {family: $family, variant: $v}) // null) as $modified
| (if $wanted == "fusion" then
      ambiguous([$families[] | select(.slug == "fusion") | .variants[].model_uid])
    elif ($model | startswith("fusion-"))
        and any($pairings[]; fusion_stem == ($model | fusion_stem)) then
      {pairing: true}
    elif $modified then $modified
    else
      (first($plain[]
        | . as $family
        | select(.slug == $wanted
            or (.family_label | ascii_downcase) == $wanted
            or (.family_label | ascii_downcase | gsub(" "; "-")) == $wanted
            # A variant id, or one without its effort: claude-opus-5-5(-high).
            or any(.variants[]; facts($family).extra == ""
                 and (.model_uid | sub(effort_suffix; ""))
                   == ($model | sub(effort_suffix; ""))))) // null) as $exact
      | if $exact then {family: $exact}
        else
          # One word of a line: the words before the first version number.
          [ $plain[]
            | . as $family
            | (.family_label | ascii_downcase | [splits("[ -]+")]) as $words
            | ([range($words | length) | select($words[.] | test("^[a-z]?[0-9]+(\\.[0-9]+)*$"))] | first) as $at
            | select($at != null and ($words[:$at] | index([$wanted])) != null)
            | {family: $family, line: ($words[:$at] | join(" ")),
               version: ($words[$at] | sub("^[a-z]"; "") | split(".") | map(tonumber))}
          ] as $named
          | if ($named | length) == 0 then
              refusal("it matches no model"; [$plain[].slug])
            elif ($named | map(.line) | unique | length) > 1 then
              ambiguous([$named[].family.slug])
            else
              ($named | map(.version) | max) as $newest
              | [$named[] | select(.version == $newest)] as $latest
              | if ($latest | length) > 1 then ambiguous([$latest[].family.slug])
                else {family: $latest[0].family}
                end
            end
        end
    end) as $found
| if ($found | has("error")) then $found
  else
    # The effort the id itself names, if it does.
    (if $found.pairing then (($model | capture(fusion_slot)) // {}) | .effort
       else (($model | capture("-(?<effort>none|minimal|low|medium|high|xhigh|max)$")) // {}) | .effort
       end) as $named
    # The configured effort, else the id's, else medium: chat's rule.
    | (if $effort != "" then $effort | ascii_downcase else $named // "medium" end) as $running
    | (if $found.pairing then
         [$pairings[] | select(fusion_stem == ($model | fusion_stem))
           | {uid: ., effort: ((capture(fusion_slot) // {}) | .effort)}
           | select(.effort)]
       else
         [$found.family.variants[] | facts($found.family)
           | select(.effort != null and .extra == ($found.variant.extra // ""))]
       end) as $levels
    | if ($levels | length) == 0 then
        {model: (if $found.pairing then $model
                 else $found.variant.uid // $found.family.slug end)}
      else
        ($levels | level($running)) as $pick
        | if $pick then {model: $pick.uid}
          else refusal("it has no effort \"\($effort)\""; [$levels[].uid])
          end
      end
  end
