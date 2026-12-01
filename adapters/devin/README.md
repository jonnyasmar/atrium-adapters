# Devin adapter

## Model names

Chat (`devin acp`) offers one id per model family, with effort as a separate
option. The terminal CLI takes a family (`claude-opus-5.5`) or a variant id
(`claude-opus-5-5-high`) and has no effort flag. `devin models list` shows both.

Both surfaces run the same model at the same effort for a profile:

| Profile model | Runs |
|---|---|
| Family (`claude-opus-5.5`) or its id without an effort | that family |
| Variant id (`claude-opus-5-5-high`) | that family at the id's effort, unless the profile sets one |
| Short name (`opus`, `sonnet`, `swe`) | the newest model of that line |
| Ambiguous (`gpt`, `gemini`) or unknown name | nothing: the launch fails |
| Fast variant id | nothing: the launch fails |

- **Effort:** the profile's, else the one the id names, else `medium`. A model
  without that level takes the nearest (`xhigh` becomes `max` where offered).
  `medium` is set because Devin's own default for a family differs between its
  chat and terminal surfaces.
- **Changed defaults:** a family or short name with no effort set no longer runs
  at Devin's own chat default for these (levels as captured on 30 Nov 2026):

  | Family | Devin's chat default | Now |
  |---|---|---|
  | SWE-2 | high | medium |
  | Kimi K3.1 Pro | max | medium |
  | Gemini 4 Neon | high | medium |
  | Muse Wonder | high | medium |
  | Nemotron 3.5 Super | high | medium |
  | Nemotron 3 Ultra | high | medium |
  | GLM-5.3, GLM-5.3 Flash | max | high |
  | GPT-5.4 | none | medium |
  | GPT-5.5, GPT-5.4 Mini | low | medium |

  An id that names an effort (`gemini-4-neon-high`) still runs at it.
- **Notices:** chat says what a name resolved to, and why a launch failed. A
  terminal cannot yet show either: Devin's header names the model it runs, and a
  failed resolution stops with atrium's "empty launch command" error.
- **Terminal only:** an effort without a model fails the launch.

`registry.json` requires atrium 0.385.0 or later: earlier chat cannot resolve
the family names this version offers. Older apps keep the version they have.

A terminal launch with a model reads `devin models list`, through your command
override when you set one.

`tests/devinModels.json` is a captured catalog with the expected result of each
case for both surfaces. atrium keeps a byte-identical copy for its chat
resolver.
