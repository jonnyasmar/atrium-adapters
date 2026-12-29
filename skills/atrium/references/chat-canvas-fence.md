# Inline canvas fences in chat

Read this when you want the user to *do* something — pick, confirm, fill in, adjust — or to *see* something plain text can't shape well, without either of you leaving the conversation. You emit a fenced code block tagged `canvas` in an ordinary reply, and the chat transcript renders it in place as a live, interactive canvas that builds as you type it.

It is **not** a tool call and **not** a note. No CLI invocation, no file on disk, no extra pane. It is text you write, rendered where you wrote it.

**Where it renders:** the agent chat transcript — an `agent-chat` pane. In a terminal pane your output goes to a terminal emulator that renders no markdown at all; there the fence is just text on screen, and a canvas note is the right tool instead. `"$ATRIUM_CLI_PATH" context --json` reports your `paneType` if you're unsure.

**The spec format and component catalog are identical to canvas notes.** This file covers only what differs. For the `Spec` shape, the `$bindState` vs `$state` distinction, and the full component catalog, read `notes-interactive-ui.md` (sibling to this file). Don't guess component names.

## Grammar

````
```canvas
{ "root": "…", "elements": { … } }
```
````

- **Backticks**, and the info string is a language tag plus optional space-separated flags. `canvas` needs no flag.
- The body is **one JSON object — a whole canvas `Spec`** (`{ root, elements, state? }`), the same JSON that lives in a note's `note.canvas.json`. Not patch ops, not JSONL.
- **`canvas` is the only language you write inline.** The one other rendered fence, ` ```html render `, shows a *published* HTML page and is printed for you by `atrium html publish` (see `chat-html-pages.md`); never write an HTML fence body inline. Inside a canvas, an `Html` block can carry a small inline visual (see "HTML inside a canvas"). `ts`, `json`, plain `html`, `bash` and everything else stay ordinary code blocks, unchanged.
- Several canvas fences in one message are fine. Each is independent and owns its own state.
- Prose before and after the fence renders as normal markdown. Keep narrating around it.
- A canvas fence **nested inside a larger fence is not extracted**. To show a spec as source instead of rendering it, wrap it in a four-backtick fence.

## A working example

You've found three failing suites and want the user to choose before you spend a turn on the wrong one:

```canvas
{
  "root": "root",
  "elements": {
    "root": {
      "type": "Card",
      "props": { "title": "Which failure do I chase first?" },
      "children": ["body"]
    },
    "body": {
      "type": "Stack",
      "props": { "direction": "column", "gap": 16 },
      "children": ["pick", "why", "go"]
    },
    "pick": {
      "type": "Radio",
      "props": {
        "value": { "$bindState": "/target" },
        "options": [
          { "value": "pty-resize", "label": "PTY resize race — 3 tests" },
          { "value": "fts-index", "label": "FTS index drift — 1 test" },
          { "value": "ci-timeout", "label": "CI-only timeout — 2 tests" }
        ]
      },
      "children": []
    },
    "why": {
      "type": "Textarea",
      "props": {
        "label": "Anything I should know?",
        "value": { "$bindState": "/notes" },
        "rows": 3
      },
      "children": []
    },
    "go": {
      "type": "Button",
      "props": { "label": "Start there", "variant": "primary" },
      "children": [],
      "on": {
        "press": {
          "action": "send_to_agent",
          "params": { "payload": { "$state": "" } }
        }
      }
    }
  }
}
```

The user gets a card, picks a radio, optionally types a note, hits the button — and the state arrives in your next turn as `{ "target": "pty-resize", "notes": "…" }`.

## Fence, note, or plain markdown?

|  | inline `canvas` fence | canvas note | plain markdown |
|---|---|---|---|
| Where it appears | in the transcript, where you wrote it | its own notepad pane | in the transcript |
| Setup | none — type the fence | `note new --type canvas --open` | none |
| Survives app restart | yes — spec and the user's input both | yes — spec and state both | yes — it's transcript text |
| Changing it later | emit a new one further down | `note canvas-patch <id>`, any turn | — |
| Input back to you | `send_to_agent` → this pane | `send_to_agent` → any pane | none |
| Survives closing the pane | no | yes | no |
| Readable by another agent | no | yes — it's a file | no |
| Costs the user | nothing | a pane and a file | nothing |

**Reach for the fence** for either of two reasons.

*To get something back:* the interaction belongs to this turn — a three-way choice you need answered before you continue, a config you want tweaked before you apply it, a plan you want approved.

*To show something:* the information has a shape markdown can't carry. Markdown is one column of text, so it has no chart, it can't put two things side by side, and it reveals every section at once. A canvas can. Reach for it when the reader would **lose** something otherwise — the trend they'd have to reconstruct from a column of numbers, the two screenshots they'd have to scroll between to compare, the six sections they'd have to wade through to reach the one that matters. Lean toward showing: if the reader would grasp it faster as a chart, a grid of metrics or tabs, that alone is reason enough.

Either way its value is that it costs the user nothing — no pane appears, no file lands in their notes, and it scrolls away with the rest of the conversation when it's spent.

**Reach for a canvas note** when the artifact needs to outlive the conversation or leave it: the user wants it open in a pane beside their work, you'll mutate it across several turns with `canvas-patch`, another agent has to read it, or it belongs in their notes as a thing they keep. Durability alone is no longer the reason — a fence keeps what the user typed too — so the question is whether the artifact needs its own home.

**Reach for plain markdown** when markdown can already carry the shape — prose, a plain table, a code block, a single image. Read-only is *not* the test: a chart is read-only and still belongs in a canvas. The test is whether anything is lost in the translation. A `Card` full of `Text` is markdown with extra steps.

**Reach for an HTML page** (`chat-html-pages.md`) when a custom page would make a better visual than the catalog's components — an architecture or flow diagram, a timeline, a small UI component, a scatter plot or heatmap, an annotated layout, anything animated. Neither medium is the default: pick whichever shows this content best, and use both in one reply when that helps. A mock of a whole screen or app is neither: it opens in the browser (`chat-html-pages.md`, "Inline, or open in the browser").

The failure mode in each direction: a fence where a note belonged leaves the artifact stranded in a transcript nobody scrolls back to, and gone when the pane closes; a note where a fence belonged litters their workspace with panes and files they have to clean up.

### Worked examples

| Situation | Reach for | Why |
|---|---|---|
| "Three suites are failing — which do I chase first?" | **fence** | You need the answer before your next move; it's spent once you have it |
| "Here's the migration config I'm about to apply — adjust anything?" | **fence** | Approval gate on this turn's action |
| "Which of these 12 files should I include?" | **fence** | Long, but still a this-turn decision — use a `Select` or checkboxes, not a wide rail |
| Release checklist the user works through over an afternoon | **note** | Wants it beside their editor, and it outlives this conversation |
| Status board you update every turn as a job progresses | **note** | Mutated across turns — that's `canvas-patch`, which a fence has no equivalent for |
| A form a second agent needs to read the answers from | **note** | A fence's state is not a file; nothing else can read it |
| Onboarding journal the user returns to tomorrow | **note** | Should survive closing the pane |
| Test pass-rate over the last 20 runs | **fence** | A trend is a chart; markdown would make them reconstruct it from numbers |
| Before/after screenshots of a UI change | **fence** | Side by side is the whole point, and markdown is one column |
| Bundle-size breakdown: 4 metrics + a table of the movers | **fence** | Magnitude at a glance, and `Metric` deltas markdown can't express |
| A long audit: 6 findings, they'll care about one | **fence** | Collapsibles let them reach it; markdown dumps all six |
| "Here's the diff summary" / a plain comparison table | **markdown** | A table is a table — markdown carries it losslessly |
| Progress you're narrating as you work | **markdown** | Prose is lighter and doesn't imply an interaction |
| One screenshot with a caption | **markdown** | Nothing to compare; a canvas adds a frame and no meaning |
| A yes/no you need answered before you go on | **canvas** (one `Question`) | Typed in chat it isn't tracked: it never reaches For you or the owner's phone |
| How a request flows through the daemon, the sidecar and the app | **HTML page** | A diagram with arrows and lanes; the catalog has no diagram component |
| The last month of releases as a timeline | **HTML page** | A custom timeline reads better than a table of dates |
| A new button or card you're proposing | **HTML page** | Layout is the point; build it with the theme tokens so it looks native |
| A mock of the whole settings screen you're proposing | **HTML page**, published with `--pane` | Shows as a card that opens in a pane, where a full screen has room. Neither is an ask: when you need his verdict, add a `Question` |

## Write it so it streams well

The transcript closes your unterminated fence and repairs the half-written JSON on every frame, so the canvas assembles in front of the user as the tokens arrive. You get that for free — but the order you write the spec in decides what the build looks like.

- **Put `root` first and define the root element immediately after.** Nothing renders until `root` names an element that exists; everything before that point is a blank frame.
- **Declare children before they exist.** A parent listing `"children": ["summary", "form", "submit"]` renders the ones that have landed and skips the rest — each pops in as you write it. That's the build the user wants to watch.
- **Write elements in the order they should appear**: shells first (`Card`, `Stack`), then contents, top to bottom.
- **Don't minify.** Newlines between elements make the build read as a sequence of steps instead of one shudder.
- **Close the fence.** An unterminated fence leaves the artifact in its streaming state.

Once the JSON parses cleanly the strict parser takes over — the same one notes use. A dangling child reference in a *finished* spec is your bug and surfaces as a missing element; it is not repaired for you.

## Pick controls that survive a narrow column

A canvas in a transcript renders at whatever width the pane happens to be, and the user can drag that width at any time. You don't know it and can't query it, so choose components that degrade rather than ones that assume room.

- **`ToggleGroup` is for 2–4 short options.** A segmented control puts every option on one rail, so it is the most width-hungry thing in the catalog. More options, or labels longer than a word or two, want a `Select` — one control, constant width, no matter how many choices.
- **Same for `Tabs`:** a handful of short labels. Long tab names in a side-by-side `Grid` column is the case that bites.
- **Give a `Grid` a `minColumnWidth`, not a fixed `columns`.** The same canvas lands in a wide notepad, a half-width chat pane, a narrow tile beside a director and a phone. `"minColumnWidth": 160` puts six metric tiles six across where they fit, 3 + 3 where five would, and two across on a phone; the rows come out even on their own. A bare `"columns": 4` still drops columns when the grid is too narrow, but never goes past four in a wide pane.
- **Need a different count per width?** `columns` takes container-width breakpoints, e.g. `{"base": 1, "sm": 2, "md": 3}` (`sm` from 400px, `md` 600, `lg` 800, `xl` 1000 of grid width, not window width).
- **Side-by-side halves still want to be independent.** Two prose or form columns at half a chat pane's width are cramped; a single `Stack` reads better unless the halves genuinely stand alone. Tiles (metrics, small cards) are what grids are for.
- Long free text belongs in a `Textarea`, which wraps, rather than a row of chips or badges, which don't.

## Usage charts: keep explanations reproducible

Read [usage.md](usage.md) before showing usage numbers. The chart kit includes
`Kpi`, `BarChart`, `LineChart`, `AreaChart`, `RankedBars`, `ColumnChart`, `DataTable`,
`Pivot`, `Heatmap`, `CalendarHeatmap`, `ScatterPlot`, `RangePlot`, `Skyline`, `Meter`,
`Records`, `Recap` and `UsageBoard`. The older `BarGraph`/`LineGraph` still accept
legacy rows.

**Default to a snapshot in chat.** Run `atrium usage query --json`; use the returned
frame as `props.data` and the exact spec as `props.query`. The explanation then
refers to the numbers the user sees. Keep the whole frame, including provenance,
coverage, units, nulls, estimates, formula and as-of time. The query enables
**Show live** and **Pin to board**; pinning turns it into a live board query.

When the user wants a live view, `props.data` can instead be
`{"$computed":"usage","args":{"v":1,"source":"spend","measure":"tokens","x":"dim:model","range":"30d"}}`.
It shows a skeleton while pending and refreshes with usage changes. This works in
notes too. Don't silently turn a historical explanation into changing numbers.
Use the native chart for its supported frame/view; custom HTML remains useful for
shapes outside the kit. See usage.md for the shape-to-component table and complete
live canvas example. `AreaChart` takes `normalize`, not an `eras` prop.

## HTML inside a canvas

An `Html` block (`{"type": "Html", "props": {"page": "<hash>", "title": "…"}}`, or `"html": "<svg …>…</svg>"` for a small inline visual) puts a custom chart, timeline, diagram or pipeline inside the canvas. Details: the `Html` section of `notes-interactive-ui.md`.

- **Use it for the drawing, not the conversation.** It is display-only: nothing inside it reaches you. Every question, choice and button for the user stays a native component, or it isn't tracked.
- **Prefer native components when they can draw it** (metrics, bar and line graphs, tables). They stream as you write; an `Html` block appears as a snapshot once the canvas settles, and the user clicks it to interact.
- **Use a bare ` ```html render ` fence instead** when the page is the whole message and there is nothing around it to structure.

## What happens to the user's input

It is kept. Whatever they type into an inline canvas is saved against the message that produced it, so they can fill a form at their own pace instead of racing to submit it.

- Survives scrolling away and back, and switching rooms.
- Survives quitting and reopening the app — the canvas comes back with their answers in it.
- **Does not** survive closing the pane. The transcript is the artifact's home; close it and the answers go with it.
- Only the most recent canvases in a pane are kept, so a very long session eventually drops the oldest.
- Still not a file: there's no `state.json`, no history, and nothing another agent can read. If the answers need to leave this conversation, that's a canvas note.

You can tell the user their input is safe. Don't tell them it's permanent — closing the pane clears it.

## Actions

The same two custom actions as notes (`send_to_agent`, `atrium_command`), with one routing difference:

- **`send_to_agent` routes back to the pane that emitted the fence.** There's no note id and no target picker — omit `target`.
- There's no note to carry a `sendFraming`, so framing defaults to `{payload}`. Pass `framing` in the action params if you want a wrapper. `{noteId}` / `{noteTitle}` have nothing to resolve to here.
- The turn arrives to you with a system header — `[from inline chat artifact in pane <paneId>]`, a blank line, then the payload. It's the same envelope shape as a canvas note's, so you can recognise which surface a submission came from without tracking it yourself.
- `atrium_command` is unchanged — see the URI table in `notes-interactive-ui.md`.
- **Provide a submit action for a custom form.** Plain `Question` elements supply their own Send. A canvas with no `send_to_agent` button is a display, not a form — which is fine if that's what you meant, and a dead end if it isn't.
- Action params read state with `{"$state": "/pointer"}`; `$bindState` is render-time only. Same rule, same trap, as notes.

## Mark each question

**Default to a plain `Question`.** If the owner can decide from a sentence and short options, use it. Use a rich question (a marked part) only when the owner needs to see the layout, UI, data, trend, before/after or numeric trade-off to decide, or needs a control to set a value (slider or number). A number in the prose alone doesn't warrant a chart.

**Read it away from the chat.** Give each decision a short title, a question line naming the action and target, and the context that changes the answer. Put shared context in the paragraph immediately above the fence. Include the consequence of each choice and any deadline or recommendation that matters. If “this”, “above” or “option B” needs the chat to make sense, rewrite it. The next-turn reminder about thin wording is advisory.

| Decision | Good | Bad |
| --- | --- | --- |
| Plain · Release timing | “Ship 1.4 tonight? Tests pass, but support returns Monday.” Offer Tonight and Monday. | “Ship it?” with a decorative test chart. |
| Plain · Export format | “Which format should payroll download? Finance imports CSV directly. XLSX preserves formulas.” | Two file icons marked A and B with “Which one?” |
| Rich · Board layout | “Which layout keeps overdue work visible at phone width?” Show both layouts at 390 px with the same cards and label the choices. | “Rows or columns?” with the previews back in chat. |
| Rich · Cache budget | “What cache limit should we set? Above 300 MB the hit rate barely improves.” Show the measured curve and a 100–500 MB slider. | “Set it here” with an unlabeled slider, or a yes/no that hides the curve. |

**Options that are pictures (atrium 0.405 and later).** When the owner should choose by looking, give each option of a `Question` a picture: `"image"` (the full path of a PNG, JPEG, GIF, WebP, AVIF, BMP or SVG file on your machine). The desktop shows them as tiles, and each opens full size to compare and pick. Web addresses, relative paths and files on another computer's share are ignored. Keep the `label` and `detail` able to stand alone: iPhone, iPad, notifications and an older atrium show only the words. Use it only when the words alone would still let the owner choose.

Put `"ask"` beside the `type` of the element holding each rich question. Include its text, visuals, fields and send buttons in that part.

**Use Why for optional evidence.** Keep decision-critical evidence visible on a marked page. A `Question`'s `why` is its reasoning in words (300 characters or fewer). Its children are the Why's visuals: any display elements (a metric row, a chart, a small table, `Tabs` of them), drawn in the same folded Why under the words wherever the desktop draws the form. Use them when a number or a trend makes the case better than a sentence. Keep them small: one row of metrics or one chart is usually enough. Where the canvas isn't at hand (a sidebar flyout away from the chat), the desktop says each visual in a text line, so give charts a `title` and tables a `caption`. The phone doesn't show a Why's visuals yet, so keep the reason in `why` too. The form's limits still hold: the question under 140 characters, option details at most 90, at most five questions per form.

```json
"grace": {
  "type": "Question",
  "props": {
    "title": "Grace period",
    "question": "Raise the stall grace period to 10 minutes?",
    "why": "Stalls doubled this week, mostly long builds.",
    "options": [
      { "value": "10", "label": "10 minutes", "detail": "Fewer false stalls" },
      { "value": "5", "label": "Keep 5", "detail": "Catches real hangs sooner" }
    ],
    "pick": "10"
  },
  "children": ["graceRow", "graceChart"]
},
"graceRow": { "type": "Grid", "props": { "minColumnWidth": 140 }, "children": ["graceP95", "graceStalls"] },
"graceP95": { "type": "Metric", "props": { "label": "p95 build", "value": 7.4, "suffix": " min" } },
"graceStalls": { "type": "Metric", "props": { "label": "Stalls", "value": 14, "change": "+100%" } },
"graceChart": { "type": "BarGraph", "props": { "title": "Stalls by day", "data": [{ "name": "Mon", "stalls": 1 }, { "name": "Tue", "stalls": 4 }] } }
```

```json
"store": {
  "type": "Stack",
  "ask": { "id": "store" },
  "props": { "direction": "column", "gap": 8 },
  "children": ["storeText", "storeNote", "storeButtons"]
}
```

- A form of marked parts tracks each decision separately. To mix plain and rich questions in one stepped desktop form, put the plain `Question` and the titled marked group beside each other in a `Stack`. A marker around the plain questions names the form. In a mixed form the owner sends one ordered set of answers. Use clear button labels and keys because answers use native question values. Each independent numeric field gets a step.
- **Always give a multi-part ask a short group title.** Whenever a canvas asks two or more questions (plain `Question` elements or marked parts), add a concise 3–5 word group title (`"title": "PTO messages to approve"` at the top level of the canvas spec, or `"ask": { "title": "PTO messages to approve" }` on the `Stack` wrapping plain `Question` elements). atrium displays it in the ask container's header bar alongside `n of m answered` and the collapse toggle (and falls back to the first question's title when missing). Don't omit it on multi-part asks.
- `id` is your name for the question (the element key if you leave it out). Add a short `title` when the part's own text doesn't say what it asks.
- **Asks that stand alone.** The owner often answers away from your chat: in HQ, the composer's asks drawer, Activity, a notification, or the phone's dock and Live Activity. There each ask shows its title, its question line under it, and its context. Write all three to make sense without the chat:
  - **The question line** is the part's own words: a `Text` inside it that asks the question as a sentence ("Which failure do I chase first?" under the title "Fix first"). A part with only a title and buttons lists as just "Fix first". When that happens, atrium tells you once, on your next turn.
  - **The context** is the paragraph you write just above the canvas. atrium keeps it with the ask and shows it above the question wherever the owner answers away from the chat, so they never scroll up for it. Say what you found and what the choice turns on. A bare lead-in like "Two questions for you:" adds nothing, so atrium also takes the paragraph above one. Keep it to a few sentences: past about 600 characters it is cut, and long context is folded. Don't repeat it inside the canvas.
- **Asking again closes the old one.** A question you post again under the same title, in any of your chats or on your board, replaces the one still waiting. When the new question has a different title, or gathers several earlier ones, list them in `replaces`: `"ask": { "id": "all", "title": "Five pending decisions", "replaces": ["scale-backups", "ask_01M77F…"] }`. Each entry is an ask id or an earlier part's `id`. An unanswered ask it names closes as replaced. One the owner already answered becomes done.
- Keep a form to about five questions: past that, group related ones into one part or split them across turns. Give each a `title` of one to three words: it names the question in the form's steps.
- **Choosing between designs on a board:** give each option `"frame": "<board>/<frame>"` instead of an `image`. They stand side by side, open large, can be tried, and parts of several can be mixed (`atrium design guide`).
- A button that isn't a question, like Refresh, takes `repeat: true` in its params.
- A canvas with a send button and no markers is tracked as one question.
- **Marked parts draw in the same question form as `Question` elements**, on desktop, iPhone and iPad. atrium supplies the frame: one question at a time with steps between them, each question's mark (answered, your suggestion, sent), Send for the whole form and Send for just the answered ones, Later and Decline, the keyboard keys, and, where the owner answers away from the chat, a header naming you with your context above it. Each part's own elements are its page: its text, layout and controls stay yours.
  - A part with two or more send buttons is a choice: pressing one picks it, and the form moves to the next question. Put each question's choice buttons inside its part.
  - A part with one send button and fields (inputs, a radio, checkboxes, a slider) is answered by its fields: atrium hides that button and presses it, with what the fields hold, when the owner sends. A value you fill in through the canvas `state` shows as your suggestion until the owner changes it.
  - Choices inside a question take atrium's question style whatever `variant` you give them: choice buttons, any `Radio` group (including alongside a draft `Textarea` or other fields), and a list of `Checkbox`es draw as the question's numbered option rows with 1–9 key picking. Other buttons and controls keep your look.
  - The steps replace any `Tabs` you put around the parts; `Tabs` inside a part stay. Don't author a Send button outside the parts: atrium's footer is the only Send, and a send outside every part is hidden.
  - Send answered leaves the other questions open.
  - On desktop even a single choice waits for Send.
- On a dashboard, give each new question a fresh element key: a finished one doesn't reopen when you edit it.
- A plain question the owner could answer in a word or a pick from a short list is still a one-`Question` canvas, not your harness's question tool: the tool's prompt isn't tracked, so it never reaches For you or his phone.

## Reserved flags

The info string carries space-separated flags after the language (`` ```canvas ``, `` ```html render ``). One flag is reserved:

- **`render`** — the opt-in for languages that collide with ordinary code blocks. Agents emit HTML code blocks constantly and expect a code block, so `html` asks for rendering explicitly: `` ```html render `` renders a published page. Its body is the small JSON reference `atrium html publish` prints, never HTML (see `chat-html-pages.md`).

Don't put `render` on a canvas fence; it's unnecessary and it will read as a mistake.

## When it comes out as a plain code block

Work down this list before assuming the feature is broken:

- **Wrong tag.** Only `canvas` renders. `json`, `canvas-spec`, `Canvas` do not.
- **Not assistant text.** Only your own streamed reply renders. Canvas fences in user messages, thinking blocks, plan cards, and framed agent-to-agent messages stay code blocks.
- **Not the main transcript.** Only the pane's own transcript renders artifacts. A reply read back inside a task drill-in or the task viewer stays a code block, so a fence you emit as a subagent won't render where the user reads your work.
- **Not a chat pane.** A terminal pane renders no markdown at all.
- **Nested in an outer fence.** Four-backtick wrappers suppress it deliberately.
- **Inline artifact rendering is switched off.** It's on by default; the user can turn it off in Settings › Appearance › Chat ("Inline canvases and pages"), and the phone has its own "Inline canvases" switch.

A spec whose JSON never parses is a different failure: you get an error in the artifact frame, not a code block. Use the frame's **Show source** toggle to read back exactly what you emitted. A spec that parses but breaks the catalog (a missing or misnamed prop, an unknown component) gets a note in the frame naming the first problem, and atrium tells you on your next turn; fix it in your next canvas.

## Common mistakes

The three slips behind most broken canvases in a week of real chats. The first one hid a new director's very first question.

- **`Text` takes `content`, not `text`.** Heading, Label and Badge take `text`; `Text` takes `content`. atrium 0.364 and later reads a `Text`'s `text` as its `content` (`content` wins when both are given), but older versions don't draw it, so write `content`.
- **There is no `Ask` component.** Use `Question` by default. A rich question is the element you mark with `"ask"` beside its `type` (see [Mark each question](#mark-each-question)), usually a `Stack` holding the question's text, its fields and its send buttons. `"type": "Ask"` is an unknown component and draws nothing.
- **`Text`'s `tone` is `default`, `muted`, `success`, `destructive` or `warning`.** Nothing else: no `info`, no `error`. `warning` draws in atrium 0.364 and later; older versions reject it, so use `muted` or a `Badge` with `variant: "warning"` when in doubt.

## What NOT to do

- **Don't use a fence for an artifact that needs its own home.** The answers are kept, but they live in this transcript and go when the pane closes — if the user should be able to open it tomorrow, or another agent has to read it, use a note.
- **Don't emit patch ops in a canvas fence.** The body is a whole spec. `canvas-patch` is the notes path.
- **Don't try to send one to another agent.** `agent message` bodies are framed, not rendered.
- **Don't re-emit a whole canvas each turn to update it.** A fence belongs to the message that produced it; a "new version" is a second artifact further down the transcript. Iterating on one live surface is what a note plus `canvas-patch` is for.
- **Don't restate the canvas in prose.** The artifact is the message. One sentence of setup, then let them use it.
- **Don't reach for it to decorate.** Static content isn't disqualifying — a chart or a side-by-side is static and belongs here — but wrapping prose in a `Card` is markdown with extra steps. Ask what the reader would lose if you wrote it as markdown; if the answer is "nothing, it'd just look plainer", write the markdown.

## Propagation note

This file lives at `skills/atrium/references/chat-canvas-fence.md` in the `atrium-adapters` sibling repo and propagates to your local skill directory (`~/.claude/skills/atrium/`, `~/.codex/skills/atrium/`, …) the next time atrium boots. **Don't trigger a reinstall yourself** — that's a user action.
