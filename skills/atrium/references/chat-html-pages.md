# HTML pages in chat

Read this when a custom page is the best way to show something: a diagram, a flow, a timeline, a small component, a custom chart, an animation — anything where full control of layout and drawing makes a better visual than canvas components. You write an HTML file, check it, publish it, and paste the short fence that publishing prints. The chat transcript then shows the page inline in the user's own theme, on the Mac and on the phone. A mock of a whole screen or app is the exception: it opens in the browser instead (see "Inline, or open in the browser").

**Choosing the medium.** Pick whatever makes the best visual for this content; neither is the default. A ` ```canvas ` fence streams as you write and is native on every device: strong for metrics, standard bar and line graphs, tables, tabs, and anything that asks the user for input (choices, forms, values that come back to you). A page gives you full control: custom diagrams and charts, timelines, small components, annotated layouts, animation. Use both in one reply when that helps. Either way, lean toward showing: when an answer has shape, a visual beats a paragraph.

**Inside a canvas:** a published page can also sit in a canvas as an `Html` block (`{"type": "Html", "props": {"page": "<hash>"}}`), framed by native components that ask the questions. See "HTML inside a canvas" in `chat-canvas-fence.md`.

**Where it renders:** agent chat panes (`agent-chat`), on desktop and the iPhone/iPad app. A terminal pane renders no markdown; there, make an HTML note instead (`notes-interactive-ui.md`).

**Requires a current atrium.** Run `"$ATRIUM_CLI_PATH" html --help` once. If the command doesn't exist, this atrium is too old: use a canvas instead.

## The flow

1. **Write** a self-contained file, e.g. `/tmp/build-times.html`.
2. **Check:** `"$ATRIUM_CLI_PATH" html preview /tmp/build-times.html`. It prints the screenshot path(s), the content height, console output and uncaught exceptions. **Look at the PNG with your image tool** before going on. Add `--theme light` (or `--theme dark`) to check the other theme if you used colour, and `--width 390` to check a phone width. A warning that the page is wider than the chat column means it scrolls sideways inline: make it fluid, or open it in the browser instead (see "Inline, or open in the browser").
3. **Publish:** `"$ATRIUM_CLI_PATH" html publish /tmp/build-times.html --title "Build times by crate"`. Publishing refuses a page that throws an uncaught exception or never settles (a busy loop); fix it, or pass `--allow-errors` if the error is expected and harmless. stdout is the fence and nothing else; warnings go to stderr.
4. **Paste** the printed fence into your reply, exactly as printed:

````
```html render
{"v":1,"page":"3f9c…","title":"Build times by crate","heights":{"390":812,"600":640,"760":540,"960":500}}
```
````

Don't edit the fence and don't retype the hash: copy it. The page is stored by its hash; the fence only points at it.

**Don't restate the page.** The reader sees it right where the fence is. Write only what the page doesn't say: the conclusion, the caveat, the next step.

## Theme tokens

Every page gets atrium's theme as CSS custom properties, injected before your own CSS. Use them and the page matches whatever theme the user has, re-theming live when they switch. `"$ATRIUM_CLI_PATH" html tokens` prints this list with the current theme's values.

| Token | Use |
| --- | --- |
| `--text` | body text (already the default `color`) |
| `--text-muted` | secondary text, captions, axis labels |
| `--accent` | links, highlights, outlines, focus |
| `--accent-fill` + `--accent-foreground` | a solid accent button or badge and its label. Never put white text on raw `--accent` |
| `--surface` | a solid panel colour, rarely needed |
| `--tile` / `--tile-strong` | translucent card fills. **Use these for cards**: they stay right over wallpapers |
| `--border`, `--hairline` | borders; hairline for subtle dividers and grid lines |
| `--hover` | hover wash |
| `--success`, `--warning`, `--error` | status colours |
| `--chart-1` … `--chart-8` | eight distinct series colours, each readable on the background |
| `--bg` | the solid theme background. The page itself stays transparent; use `--bg` only where something must be opaque |
| `--font-sans`, `--font-mono` | the app's UI font and the user's code font |
| `--text-size` | the user's chat text size (already the default `font-size`) |
| `--radius`, `--radius-sm` | corner radii |

Defaults are at zero specificity: `html, body` have no margin, a transparent background, `color: var(--text)` and `font: var(--text-size)/1.5 var(--font-sans)`; links use `--accent`; `color-scheme` follows the theme, so form controls and `light-dark()` match. Any CSS you write wins over all of it, and setting a token on `html` or `:root` overrides it.

## Layout rules

- **Transparent page.** Don't paint `html`/`body`. The page sits on the chat's own surface.
- **Fluid width.** The page is shown at whatever width the chat column has, from about 360 px on a phone to about 1000 px. No fixed page widths, no horizontal scrolling. Use `max-width` plus percentages, flex or grid. `preview` and `publish` warn when the content is wider than the column.
- **Works on a phone, opened or inline.** The owner often reads on a phone, pages opened with `html open` included. At 390 px wide, sticky or fixed chrome (a toolbar, a scene switcher) fits one short row or scrolls away; only content meant to scroll sideways does, in its own box (a wide table, code, a desktop-size mock frame); tap targets are at least 44 px. When the project keeps a shared top bar for its mocks, use it instead of building one. Before you hand a page back, preview it with `--width 390` and look at the PNG.
- **Fixed heights for charts.** Give SVG/canvas charts an explicit pixel height (`height: 240px`), not one derived from the viewport.
- **No `100vh` / `100dvh`.** The frame sizes itself to your content; viewport-relative heights have nothing sensible to resolve against.
- **No outer card or banner.** The transcript already frames the page with its title.
- **Self-contained is best.** Inline CSS and JS. The network is open, so a CDN script or font works, but the page renders without it on a slow connection only if you keep the essentials inline.
- **Local images:** reference them by absolute path (`<img src="/Users/me/chart.png">`) or relative to the HTML file; `publish` inlines them. Images over 2 MiB and non-image files are refused.
- **Size cap:** 4 MiB per page after inlining; titles up to 200 characters.

## Inline, or open in the browser

Paste the fence for any page; how it shows follows from the page. A page up to about a screen tall draws inline. A taller one becomes a card by itself: its title, the top of the page, **Open** (in a browser beside the chat) and **Show inline**. A full mock or an interactive page (scenes to click through, sorting and filters, a theme toggle) gets the same card whatever its height when you publish it with `--pane`. A page that asks questions (`data-ask`) always draws inline, where they're answered (`--pane` is ignored there). A page with a width of its own (a 1280 px layout) scrolls sideways inline, so make it fluid.

- **Open it yourself:** when the reader should have it full size now, such as a mock to click through. Skip steps 3 and 4 and open it: `"$ATRIUM_CLI_PATH" html open /tmp/mockup.html` (or a page hash). Never `browser open file://…` the file yourself — `html open` is what gives the page the theme tokens, its painted background and the image lightbox below. It opens where `atrium browser open` would put the page: a director's own browser beside its chat, otherwise your room. A director's open while the owner is away also reaches his iPhone and iPad as a For you "Check the page" (`references/hq.md`, Your browser). From a delegated run, add `--show` to put it in your director's browser. The page keeps the user's theme and stays interactive. `--title "…"` names the browser tab. In chat, say what to try; don't paste the inline fence for it, and don't `--check` publish it (that files only from a pasted fence). Pass `--look-for "<what to judge>"`: a director's open files a Look while the owner is away, a worker's `--show` always. When you need his verdict, or you're a director and he's at the desk, add a `Question` canvas in the same reply so it waits in For you (SKILL.md, "When something waits on the owner"). A page that reads in the chat goes the other way: publish it with `--check` and paste its fence (below).
- **A director relaying a worker's mock:** open it with `"$ATRIUM_CLI_PATH" html open <hash>` (the hash is in the fence the worker printed) instead of pasting that fence. A director opening any page for the owner passes `--title "…"` and `--look-for "…"`, so his "Check the page" item says what the page is and what to judge.

Every inline page also has an **Open in browser** button beside Copy, so the user can pop out any page you did put inline.

## Mocking an existing app

When a page mocks an existing app's UI, in atrium or anywhere else, the theme tokens give you its colours, not its look. A sketch built from tokens alone reads as a different app, and the reader can't tell your proposal from your redrawing. Start from screenshots of the real surface and from the app's real component styles: resolve their classes, sizes, spacing, radii, fonts and icons into the page's CSS. If the project keeps a mock kit, a page of its real components already resolved, copy from that. Keep every part that already exists exactly as it is, and change only what the mock proposes. Before you publish, compare the page with a screenshot of the real surface at the same size; the unchanged parts should be indistinguishable from it. Mark what's new with numbered callouts beside the UI, not by styling the new parts differently.

## Interaction

Pages can be interactive. On desktop the page shows as a snapshot until the user clicks it; then it runs live. On the phone, tapping the card opens it full screen.

- **Links:** ordinary `<a href="https://…">` links open in the user's browser. `window.open` does the same.
- **Images open in a lightbox, free.** Every `img` (or a `picture`'s `img`) that isn't inside a link gets a zoom-in cursor and opens full size on click: fitted to the viewport, a second click or a scroll shows it at 100%, Left and Right step through the page's images under an "n of m" counter and the image's alt or `figcaption`, and Esc or a click on the backdrop closes. Inline pages use atrium's own lightbox; a page opened with `html open` carries an equivalent one of its own, drawn on the theme tokens. Images your script adds later are covered too — nothing to add, including for screenshots, mocks and image grids. If the page already ships a viewer of its own, keep this one off with `data-atrium-lightbox="off"` on `html` or `body`.
- **Send to the agent:** `atrium.send(payload)` (returns a Promise) sends `payload` back to you as a user turn, framed `[from inline chat artifact in pane <paneId>]` followed by the payload as JSON, the same envelope as a canvas submission. `atrium.send(payload, { framing: "Picked: {payload}" })` wraps it. It only works right after the user clicks or taps inside the page, and at most once every 2 seconds; a refused send rejects the Promise, so show "click to send" if you rely on it. **To ask the user something, mark questions instead (next section):** a send isn't tracked, and it's lost if you aren't running. On a page that marks questions, `atrium.send` is refused.
- **Replies:** the user can select text in your page and press R (or Q), as with chat text. It arrives as their reply quoting your page's words, framed like any reply to your text.
- No access to atrium itself: no `atrium://` commands, no files, no other panes.

## Ask questions in a page

A page can ask the user questions and keep its own layout: mark them on your markup. Publishing turns them into one tracked ask, exactly like a canvas of `Question`s. It waits in For you and in the chat's drawer. The user can answer it, defer it (Later) or decline it, on the desktop and the phone, and their answers wait for you if you aren't running.

```html
<section data-ask="layout" data-ask-title="Layout">
  <h2>Which layout for the run list?</h2>
  <div class="atrium-choices">
    <div class="atrium-choice" data-choice="dense" data-choice-label="Dense list">…your mockup…</div>
    <div class="atrium-choice" data-choice="cards" data-choice-label="Cards">…</div>
  </div>
</section>
<section data-ask="notes" data-ask-title="Anything else" data-ask-input="words">
  <h2>Anything else before I build it?</h2>
</section>
```

- **Write every question and every choice in the HTML, never by script.** atrium reads the file, not the running page, so a `data-choice` your script adds can't be answered, and publishing stops. Your script may still fill in what's inside a choice. Don't show a pick yourself ("You picked A"): style `data-atrium-picked`, which atrium sets only when it has taken the pick.
- **`data-ask="<id>"`** marks one question. The id is your name for it: letters, digits, `-` and `_`, up to 64 characters.
  - The question's text is `data-ask-question`, or else the first heading inside the element.
  - `data-ask-title` is its one-to-three-word tab title.
- **`data-choice="<value>"`** marks one answer inside a question. Use any element, such as a card, a mockup or a row. Its label is `data-choice-label`, or else its heading or text; `data-choice-detail` adds a line under it.
- **`data-ask-input`** says what the question takes: `choice` (the default when it has choices), `choices` (several), `words` (the default with no choices) or `number` (with optional `data-ask-min`, `-max`, `-step`, `-unit`). `data-ask-recommend="<value>"` marks your own pick. The form preselects it but shows it as suggested, dimmed with a "Suggested" mark, until the user accepts or changes it.
- **atrium draws the answer form under your page.** It holds the option rows, a "Your words" box per question, "N of M answered · K suggested", Later, Won't answer and Send. While suggestions are untouched, Send reads "Send · accept K suggested", so that one click accepts them. Clicking a marked choice on your page picks it in that form too. Where a pick can't be taken (the page opened outside its chat, or already answered), the click never reaches your script and a short line says so. Words, Send, Later and decline happen only in atrium's form, so don't draw your own submit button.
- **Style picks as you like.** A picked choice gets `data-atrium-picked`, and an answered question gets `data-atrium-answered`. By default a picked choice gets an accent outline. The optional `atrium-choices` / `atrium-choice` classes give you a ready-made card grid; your own CSS always wins over both.
- **Publishing warns** about anything it can't track (a missing question, a duplicate id, a choice outside a question) and about breaking the guidance limits:
  - about 5 questions;
  - up to 6 choices each;
  - titles of 1–3 words.
- **The answers reach you** as a tracked answer per question, the same as a canvas's. A question sent with your pick as it stood says "(accepted as suggested)", and its structured answer carries `suggested: true`: the user accepted your pick as it stood. Read nothing into a part without the flag, since older versions of atrium leave it out.
- **The user may send some answers first.** Those reach you as a `partial` delivery whose `pending` lists the questions still to come, and the ask stays open. The rest arrives later as one `answered` delivery that carries only the new answers.
- **Posting it again replaces it.** A page published again with the same title replaces the unanswered one. To keep the name when the title changes, set `data-asks-id` on `<html>` or `<body>`. Use `data-asks-replaces` to name earlier asks it gathers. `data-asks-title` sets the title the ask shows in For you, which is the page title by default.
- **Only an `html render` fence in the chat asks.** The same page inside a canvas `Html` block stays display-only.

## Pages that wait to be seen

For a page the user should look at but not answer, such as a draft to read or a before-and-after, publish it with `--check`, and say what to look at with `--look-for` (one line, at most 140 characters, shown on the item; without it the item takes the first line of your reply, else the page's title): `"$ATRIUM_CLI_PATH" html publish /tmp/notes.html --title "Release notes draft" --check --look-for "Is the breaking-changes section clear?"`.

It waits in For you as "Check the page" on every device, whether or not the owner is at the desk; it's filed when your turn ends with the fence in your reply. It settles once the user has looked at it: opened it, or had it on screen for a couple of seconds. Many waiting pages can be cleared at once with Mark all seen. You're told when they've looked at it. A page that marks questions already waits for its answers, so `--check` is ignored there.

A director files a page's ask (its questions or its `--check`) under an initiative with `--initiative ATR-n`, or nowhere with `--initiative none`. A Done initiative takes nothing: the page still publishes, with a warning, and its ask is filed as if unnamed. Without it, the ask follows the turn, and a turn a report woke leaves it unfiled unless you wrote the marker (`references/hq.md`, Initiatives).

## When it doesn't render

- **The command doesn't exist:** atrium is too old. Use a canvas.
- **"No renderer reachable" from `preview`:** no atrium desktop app is attached to this machine's daemon (a headless Linux box, or the app is closed). `publish` still works, but stores the page unchecked; check the page carefully yourself.
- **Shown as an HTML code block:** you wrote the HTML inline. Pages are never inline: publish, then paste the printed fence. A plain ` ```html ` block always stays a code sample.
- **"This page is no longer stored":** the fence's hash doesn't match a stored page, usually because the hash was retyped instead of copied. Publish again and paste the new fence.
- **Inline canvases and pages are switched off** in the user's Settings: it shows as code.
