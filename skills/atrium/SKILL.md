---
name: atrium
description: "Interact with the atrium workspace — panes, rooms, tasks, browser, agents, themes, hooks, config, and more — via the atrium CLI. Use when the user references any atrium concept, wants to control their workspace, collaborate with other agents, manage task cards, read/write terminal panes, open or drive browser panes, switch rooms/themes, or authorizes native computer control, and whenever you need an API key, password or login (never ask for one in chat). IMPORTANT: when inside atrium (ATRIUM=1 env var is set), ALWAYS prefer this skill over Playwright MCP or other browser MCP tools for anything browser-related — atrium browsers are visible workspace panes, not headless automation. Only functional inside atrium."
---

# atrium — workspace control for AI agents

You're running inside **atrium**, a resumable development environment for AI coding agents. Every workspace is a mosaic of **panes** (terminals, editors, browsers, AI agents) grouped into **rooms** (the user-facing word for tabs), belonging to a **workspace** (a project directory). You control all of it through the `atrium` CLI.

## Golden rule: discover via `--help`

**This skill is intentionally high-level** — it tells you what atrium can do and the conventions you need, not every flag. The CLI is the only source of truth that can't drift:

```bash
"$ATRIUM_CLI_PATH" --help                   # top-level verbs
"$ATRIUM_CLI_PATH" <command> --help         # a command's surface
"$ATRIUM_CLI_PATH" <command> <sub> --help   # exact args/flags for one action
"$ATRIUM_CLI_PATH" commands                 # dynamic/extension commands
```

**Before invoking any subcommand whose flags you don't remember, run `--help` on it.** Don't guess flag names from this file.

## What atrium can do

Each bucket is one top-level verb. Run `<verb> --help` for its full surface.

- **`usage`** — Query usage, inspect coverage, ask for a query, and manage Usage boards and widgets. Read `references/usage.md` for chart frames, snapshot vs. live data, formulas and provenance.
- **`task`** — Kanban task cards with statuses, priorities, labels, comments, workspace scoping. Human IDs like `ATR-12` alongside UUIDs.
- **`pane`** — Create, read, write, focus, close, rename, resize, split panes (terminals, editors, browsers, agent sessions). `pane read` returns what the user sees: a terminal's rendered text, or an agent chat's whole transcript, compactions included. `--lines N` (default 200), `--offset N` to page back, `--from-start` to read from the oldest line. Your own chat's earlier chapters: **Searching past sessions** below.
- **`transcript`** — Indexed full-text search across your history (`transcript search "<words>"`): every chapter of your main chat, side chats, and delegated worker runs, ranked newest-relevant first, with exact `pane read --around <anchor>` commands.
- **`note`** — Workspace-scoped notes in four modes (markdown, sketch, canvas, html): new / list / read / write / search / open / delete / `canvas-patch` / history. Markdown supports mermaid via fenced code blocks. See **Notes** below.
- **`design`** — Design boards: designs side by side on a canvas beside a chat. Only when you're asked for one or about one, or your brief names one; never offer it. Read `design guide` first. If that fails, this atrium has no boards yet: use an HTML page.
- **`room`** — List, switch, close rooms.
- **`workspace`** — List, create, switch, delete workspaces (project directories with their own pane layouts).
- **`worktree`** — Create/list/remove git worktrees, each bound to its own child workspace. **Use `worktree create`, never raw `git worktree add`** — see **Worktrees** below.
- **`workspace-command`** — The project's shared Run menu of named background commands (dev server, watcher, etc.): list / status / start / stop / restart / logs / clear. **Check before you launch**, and use what exists: `create` / `edit` / `delete` are rare — see **Workspace commands** below.
- **`browser`** — Drive browser panes: navigate, click, fill, type, press, select, scroll, eval JS, screenshot, snapshot, wait, read attributes. Always prefer this over Playwright or any browser MCP. Every verb works on a pane the user can't see — see **Never take the user's focus** below.
- **`secret`** — Keys, env vars and logins the user keeps in atrium: list / request / run. You get access, never the value. See **Secrets** below.
- **`companion`** — A connector's vendor API and CLI (GitHub, Stripe, Vercel, Cloudflare, Supabase) with the token atrium keeps: list / api / run / skill. See **Vendor APIs and CLIs** below.
- **`agent`** — List active agent panes and send framed messages between them. See **Agent-to-agent messaging** below.
- **`theme`** — List and switch themes.
- **`config`** — Read/write atrium settings.
- **`hook`** — Emit adapter lifecycle events manually. Niche.
- **`context`** — Print the caller's workspace, room, adapter, working dir. Cheap way to orient.
- **`commands`** — Enumerate dynamic commands from installed extensions.
- **`capture`** — QA Capture bundles (recorded sessions). See **QA Capture bundles** below.
- **`computer`** — Governed native-app and desktop control: `observe --app` for a ranked, budgeted element projection, `do` for a multi-step program, `action`/`verify`/`zoom`, plus launch, clipboard, browser and native-menu primitives, session state and diagnostics. See **Native computer use** below.
- **`version`** — Show atrium version.

If you need a capability not listed, it probably lives inside one of these verbs — check `--help`.

## Environment contract

atrium exports these to every pane:

| Variable | Meaning |
|---|---|
| `$ATRIUM_CLI_PATH` | Absolute path to the atrium binary for this install (stable/dev/beta). **Always** invoke via this variable, in double quotes (the path may contain spaces), never bare `atrium`. |
| `$ATRIUM_PANE_ID` | UUID of your pane. Useful for relative ops like `pane create --split $ATRIUM_PANE_ID`. |
| `$ATRIUM_CUA_SESSION` | Stable computer-use session id for this pane. `computer` commands use it automatically. |
| `ATRIUM=1` | You're inside atrium — prefer this skill over other tools. |

**Pass `--json` whenever you're the one reading output.** Every command accepts it and emits structured JSON instead of the human table. Omit it only when piping into a terminal the user is watching.

## ID resolution

- **Tasks**: `ATR-12` (case-insensitive) **or** a full UUID **or** any unique UUID prefix.
- **Panes / workspaces / rooms / agents**: full UUID **or** any unique prefix (min 3 chars). Human-mode lists show the shortest unambiguous prefix; `--json` lists always emit full UUIDs.

If a prefix matches more than one ID, the CLI lists candidates and fails loudly — type more characters.

## Remote locations (agents and projects on another machine)

A project can be bound to a **remote location**, in which case its terminals,
agents and files all live on that machine — not this one. Two consequences you
have to know about, because the default answers are scoped to this machine:

- **Listing.** A bare `agent list` / `pane list` only sees THIS machine's.
  `agent list --all-locations` adds every paired location's agents, each tagged
  with the location it runs on. `agent list --location <name>` targets one.
  **If you are looking for a peer agent and find none, run `--all-locations`
  before telling anyone there isn't one** — remote agents are invisible to the
  bare form, and "no other agents" is the wrong answer, not an empty result.
- **Reading a row.** Two columns answer two different questions. `lifecycle`
  is the process verdict from the machine that runs the pane: `running`,
  `resuming`, `idle` (a session is recorded but nothing is running it — `agent
  wake <id>` or a message starts it back up), `exited`, or `unknown` (the
  runtime lives on a third machine). `status` is the activity verdict:
  `working`, `waiting` (a live agent finished its turn and is blocked on the
  user), `needs-permission`, `resumable` (a chat session with recorded activity
  and no live engine — nothing is blocked on you; it is waiting to be picked
  up), `idle` (dismissed, or nothing recorded), `exited`. `since` (`--json`) /
  the age column is when that status began. "Who is blocked on the user right
  now" is `status` in `waiting` / `needs-permission`, not `resumable`.
- **Addressing.** A remote agent is `<id>@<location>` — e.g.
  `agent message 43db992e@srv1844920 "…"`. That form also reports which route
  it took. A bare `<id>` works too when it is unambiguous, and messaging is the
  same verb either way: **`agent message` reaches an agent on another machine
  exactly like a local one.** You do not need ssh, and you must not shell into
  the box to talk to an agent atrium already owns.

```bash
# Who else is running, anywhere?
"$ATRIUM_CLI_PATH" agent list --all-locations

# Talk to one of them, on whichever machine it lives on.
"$ATRIUM_CLI_PATH" agent message 43db992e@srv1844920 "Taking the API half — you take the UI."
```

## Key conventions

**`--source` on task ops.** Every task create/update/comment/label takes `--source`. Use `"adapter:<your adapter>"` (e.g. `"adapter:claude-code"`) for your own actions; `"user:<name>"` only when acting for a human.

**`--source` on note ops.** `note new`/`note write` take `--source agent` to flag a note agent-authored in `meta.json` (the notes UI shows an "agent" badge and lets users bulk-hide them). This is a flat enum (`user` | `agent`), NOT the `"adapter:<name>"` string `task` uses.

**"Room" not "tab" in user-facing text.** The backend still says `tab` internally; the user sees "room" everywhere. Narrate with "room".

**Agent-to-agent messaging is framed and asynchronous.** `agent message <pane-id> "<text>"` wraps your text with sender identity and a reply command before injecting it into the recipient's stdin. The target can also be an HQ director's name or slug (`agent message vitruvius "…"`), which reaches its main chat; the sender is named as the best identity atrium knows: a director's or staff member's name, else the pane's title, else its adapter. For long or code-bearing messages, pass `--file <path>` (`--file -` reads stdin) instead of inline text. The message keeps the same framing and transcript rendering. Three consequences:

1. **Don't introduce yourself or paste reply instructions** — atrium does both. Just write the content.
2. **Don't poll `pane read` for the reply.** When the other agent replies via `agent message`, atrium injects the framed reply into your stdin as a fresh turn. Send, end your turn, and wait — like messaging a human collaborator, not screen-scraping their terminal.
3. **Pass `--no-reply` when you don't need one.** The default footer asks the recipient to reply, and they generally will — so a status update or a heads-up costs both of you a round trip you never wanted. `--no-reply` keeps your identity on the message but asks them not to message back; they still read it, act on it, and take their turn as normal, and the footer keeps your address for the case where it genuinely blocks them.

   The test is not what kind of message it is — it's **do you need something back from them before you can proceed?** No → `--no-reply`. That covers status, steers, hints, corrections, heads-ups, and handoffs where they own the next step. Yes → default. Questions, requests, and anything you're about to wait on keep the reply hint.

**Reactions in your chat.** In an agent chat pane, `chat react <emoji>` puts an emoji reaction (any single emoji) on the user's latest message in your own chat (`--message <id>` for an earlier one, `--remove` takes it back). It never starts a turn. When the reaction is your whole reply, end your turn with the same emoji as your only text; atrium folds it into the reaction. The user can react to your messages too, down to one paragraph: atrium tells you right away (in the middle of your turn if you're working) or, if your chat isn't running, at the start of your next turn. A reaction needs no reply unless it changes something.

**Browser snapshot → ref → action loop.** Before you click/fill/type/select on a browser pane, run `browser snapshot <pane-id>` for an accessibility tree where each interactable has a short ref (`e1`, `e2`, …). Pass refs to `browser click`/`fill`/etc. Re-snapshot after the DOM changes — refs aren't stable across navigations.

**File uploads and trusted double-clicks:** `browser cdp` supports both. An upload attaches a file from the machine running the browser, so use only the file the user authorized for that destination. Inspect the page first and resolve the input's current DOM node; snapshot refs are not CDP node IDs.

```bash
"$ATRIUM_CLI_PATH" browser cdp <pane-id> DOM.getDocument --params '{"depth":0}'
"$ATRIUM_CLI_PATH" browser cdp <pane-id> DOM.querySelector --params '{"nodeId":<root-node-id>,"selector":"input[type=file]"}'
"$ATRIUM_CLI_PATH" browser cdp <pane-id> DOM.setFileInputFiles --params '{"nodeId":<input-node-id>,"files":["/absolute/path/to/authorized-file"]}'
```

Use the node IDs returned by the first two calls, and a selector that identifies the intended input if the page has several. Resolve again after navigation or a DOM replacement. Verify the attachment in the page before submitting the form.

For a trusted double-click, take a fresh snapshot and use a point inside the target's current viewport bounds. Send the press and release in order:

```bash
"$ATRIUM_CLI_PATH" browser cdp <pane-id> Input.dispatchMouseEvent --params '{"type":"mousePressed","x":<x>,"y":<y>,"button":"left","clickCount":2}'
"$ATRIUM_CLI_PATH" browser cdp <pane-id> Input.dispatchMouseEvent --params '{"type":"mouseReleased","x":<x>,"y":<y>,"button":"left","clickCount":2}'
```

Verify the resulting page state. Events created with `browser eval` are synthetic and may be ignored by controls that require trusted input.

**Browsers: open one per task, then navigate it.** Every page you open is a live browser in the user's room, and a room full of them slows atrium down and can freeze it on launch. So:

1. Open the first page with `browser open <url>` and keep the `paneId` it returns. For every page after that, move the same pane: `browser navigate <pane-id> <url>`.
2. Run `browser open` again only to get back a page you lost track of. If a browser in your room already shows that URL, you get that pane back (`reused: true`, nothing reloads).
3. Never open `about:blank` as a placeholder. Open the page itself once you know its URL.
4. Close each browser you opened once you're done with it: `pane close <pane-id>`. At the end of a QA or verification pass, close every one you opened unless the user asked to keep it.
5. Navigate and close only browsers you opened. A `reused: true` answer can hand back the user's own page: use it, but don't move it somewhere else or close it.

A new page stays in your room: it opens as a subtab on your room's browser or, if your room has none, in a new browser to your right. `placed` says which (`reused` / `subtab` / `split` / `new-room`). Once a page leaves your room with 6 or more browsers, the answer adds `roomBrowserCount` and a line saying so. Treat that as a signal to navigate or close a browser instead of opening another. A reused page is whatever it last loaded, so after changing the code behind it run `browser reload <pane-id>` before you look. Don't hand-place browsers with `pane create --split`, and only pass `--new-room` when the user asked for a separate room.

**In HQ, a page opens in the director's browser.** From an HQ director (its main chat or a side chat), `browser open <url>` opens the page in the director's own browser, beside its chat in HQ where the owner is looking, as a subtab (`placed: "director-browser"`); a URL already open there is reused. The page comes to the front and the owner's keyboard stays where it is. The owner asked to see a page: the default, plus `--focus` only if they're about to use it. Browsing for your own work: `--background`, so it waits behind whatever the owner is looking at. `mine` is the subtab showing, `browser tabs` lists the subtabs with their ids, and every browser verb takes a subtab id. A delegated worker or staff run shows the owner its work, like a UI change, with `browser open <url> --show`: the page opens in front in its director's browser as a subtab labelled with the worker and card, and the delegation's Work row and report get a Show link. Add `--focus` only when the owner asked to see it now. Navigate and close your own subtab like any browser.

**Never take the user's focus.** Focusing a pane switches the user's room and takes their keyboard mid-sentence — they're usually typing to you while you work. It is opt-in everywhere for that reason: `pane create --focus`, `browser open --focus`, `agent launch --focus`, plus the explicit `pane focus` and `room switch`. Pass one of those ONLY when the user asked to be shown something.

Nothing about driving a pane requires focus, so there's never an incidental reason to take it. Browser panes in particular: screenshots render from Chromium's own content model and a pane in another room is force-mounted offscreen on first use, so `snapshot` / `click` / `fill` / `screenshot` all work on a pane that was never visible. Don't focus a browser pane, or switch to its room, to drive it.

**Page comments: reply on the comment.** The owner leaves comments on a page in a browser's comment mode and sends them to you; each arrives with its id (`(id: …)`). After you act on one, answer it where the owner reads it: `browser annotations reply <id> "<what you changed>"`. Your reply joins the comment's thread on the page, signed with your name, and its pin shows the owner there's a new reply. A reply never resolves the comment; resolving is the owner's. `browser annotations list --url <page url>` shows each comment with its thread (`replies`: author, body, time). Old comments have numbered ids that repeat across pages: if a reply says the id is on several pages, add `--url <page url>`. Replying works while the owner drives the browser.

**Spawning another agent: leave the surface to atrium.** To start another agent in its own pane, run `pane create --adapter <name>` (add `--split "$ATRIUM_PANE_ID"` to open it beside you), or `agent launch <definition-slug>` for a saved agent definition. **Don't pass `--type terminal` or `--surface terminal`** unless the user asked for a terminal session. With either flag left out, the pane opens as a chat pane when the adapter supports chat, following the user's launch profile and launcher choice. If the result has `surfaceFallback`, chat wasn't available and you got a terminal instead. Relay its `warning` sentence to the user rather than retrying. If the launch is refused because chat availability couldn't be checked, retry it once as-is; don't switch to a terminal on your own.

**Choose whether to leave, dismiss or close a pane:**

- Leave a pane running and idle while it awaits a reply, review or external work. A delegated agent stays available after its report.
- Dismiss a finished agent you may resume with `agent dismiss <pane-id>`: it stops the process and preserves the session/card; `agent wake <pane-id>` resumes it.
- Close a pane you no longer need with `pane close <pane-id>`, such as your finished browser or scratch terminal. A closed pane is no longer addressable by `agent message`.
- Only clean up panes you own or were asked to manage. Do not dismiss or close another person's active work.
- Read the result: dismissing an already idle pane returns an error, and `pane close` distinguishes `closed` from `scheduled`.

**Closing your own pane just works — don't schedule it.** `pane close "$ATRIUM_PANE_ID"` on your own pane waits for your current turn to finish, so your final reply still lands and the pane goes after it. It reports `status: scheduled`. Do NOT hand-roll the delay with `nohup … sleep N &` or any other background job: some harnesses reap their tool shell's process group when the command returns, so the close never runs and the pane stays open. `--now` closes immediately (cutting the reply you're writing); `--after-turn` gets the same courtesy when closing somebody *else's* busy agent pane.

More generally: **never background an atrium CLI call.** Run it in the foreground and read the result — a backgrounded one may be killed before it reaches atrium, and you'd have no way to know.

**`pane close` reports what happened, not just that it was accepted.** `closed` = verified gone. `scheduled` = waiting on the turn. A non-zero exit means the close did NOT land — say so rather than reporting success.

**Adapter-side install/config is atrium's.** Don't hand-edit files under `~/.atrium/adapters/` or seed skills yourself — reinstall the adapter from Settings instead.

**Discover adapters before building one.** `adapter list` lists installed adapters, not everything atrium supports. The registry cache at `$ATRIUM_DATA_DIR/adapter-registry/last-known-good.json` lists available definitions; it can be absent or older than the remote registry. Check both before building a custom adapter. When installation is part of the user's request, use `adapter install <name>` to fetch and validate the definition, hooks and skills on the addressed machine (`--location <name>` for a paired location). The vendor's executable is separate: an installed adapter does not prove that executable is installed. Check `adapter list` afterwards and `adapter show <name>` for launch options. Don't reinstall adapters merely to refresh this skill.

## Secrets

The user keeps API keys, env vars and logins in atrium. You use them by name and never see the values. **Never ask the user to paste a key, token, password or 2FA code into chat, and never print one** (`env`, `printenv`, `echo $KEY`, `cat .env`) or write one into a file, note or message.

- `secret list --json` — what you may use: names, kinds, whose they are, where they come from. Never values.
- `secret request <NAME> --kind env|login|secret --why "<one line>"` — asks the user for one you don't have. A login adds `--site <domain>`. A card goes up in your chat and on the user's phone, and the command **returns at once: end your turn.** If you already have it, it answers `granted` right away.
- `secret run --env <NAME> [--env VAR=NAME] -- <command> [args]` — runs a command with the secret in its environment. Non-interactive only (no stdin, no TTY), so not for tools that prompt. Its output comes back with each value replaced by `[secret:NAME]` for the exact value, shell-quoted xtrace / `printf %q` / `declare -p` forms, base64, JSON string escapes, and plain percent-encoding (all-upper and all-lower hex; RFC, slash-safe, and `quote_plus`). Startup shell xtrace is turned off (`bash -x`, `-o xtrace`, `SHELLOPTS` / `BASH_XTRACEFD`, including flags between `-c` and the script); a `set -x` *inside* the script is not rewritten — known values are still scrubbed, but derived ones are not. Ambient credential-shaped env (`*_TOKEN`, `*_KEY`, `*_PASSWORD`, …) is omitted from the child and named on stderr — pass `--env NAME` for each one the command needs (e.g. `VERCEL_TOKEN`), or it may silently fall back to a stale local credential. **Not scrubbed** (same class as derived): **derived values** (a hash of the secret, a freshly generated session secret) and **exotic encodings** (mixed-case percent hex). Pipe derived bytes straight into the consuming command and never echo, log or `set -x` around them or around those encodings. The exit status is the command's.
- `browser fill-login <pane-id> <login> [--submit]` — types a saved login into the page's sign-in form with real key events: only on the login's own site, over https, and not on a page you ran `eval`, `cdp` or `wait --function` on since it loaded (reload it first). `--otp` also types the code of a 1Password login. Password fields can't be read back.
- `secret browse [<words>] [--site <domain>]` — the user's 1Password items by title, vault and site (never usernames or values), so you can ask for the right login by name: `secret request <NAME> --kind login --site <domain>` naming the item in `--why`.
- `secret grant <NAME> --to <agent-slug|pane:ID> [--once | --expires <s>] --why "<one line>"` — lets another agent use a secret you hold, once or until revoked. Only what you hold, never to yourself or the agent you work for, never wider or longer than your own access; the user sees every grant. `secret grants` lists yours; `secret revoke <grant-id>` ends one you made.
- `secret rejected <NAME> [--why "<one line>"]` — when a secret you used didn't work (a sign-in refused the password, an API refused the key). One from 1Password is read again, with the user's approval when needed: try again if it says it changed; if it says 1Password has the same value, tell the user and stop retrying. Report once; repeats change nothing.
- `browser hand-off "<what the user should do>" --pane <pane-id>` — for a step only the user can take: a login you don't have, a 2FA code, a CAPTCHA. **Returns at once: end your turn**, and wait until it's done before acting on that page. Read-only access remains available. `--done-when-url <substring>` finishes it as soon as the page reaches that address.
- An HQ director's own browser is `mine` (the subtab it shows), accepted wherever a browser verb takes a pane id (`browser fill-login mine <login>`; `browser hand-off` defaults to it for a director). Everyone else names a pane.

**The answer comes as a turn.** You don't poll: when the user answers, atrium wakes you with one line, `[atrium · secrets] The owner gave you OPENAI_API_KEY…` (or declined it, or it ran out), or `[atrium · browser] The owner finished: …`. Pick the work up from there. `--wait [--timeout <s>]` on `request` or `hand-off` waits in place instead (up to 600 s); the card stays up either way.

A delegated run may use whatever the agent that delegated it may use. If you need one you don't have and you're working for another agent, say exactly which in your report instead of requesting it.

## Vendor APIs and CLIs (companions)

For what a vendor's connector can't do (deletes, payouts, releases, secrets, domains), use its companion. atrium injects the token; you never see it.

- `companion list` — which companions you can use, whether each has its token and CLI.
- `companion api <id> [-X METHOD] <path> [-f key=value]… [--input file]` — the vendor's REST API, like `gh api`: GET unless `-X`, POST when fields are given. **GET and HEAD run at once**; other methods (and the few reads that return secrets) wait for the user's approval card.
- `companion run <id> -- <args>` — the vendor's CLI (`gh`, `stripe`, `vercel`, `wrangler`, `supabase`) for local work like deploys. **Every CLI command waits for approval**, so prefer `companion api` for reads. No stdin or TTY: pass the flags that skip prompts. Commands that print or change the CLI's own sign-in are refused.
- `companion skill <id>` — how to use it here, then the vendor's own skill.

A held call prints its handle; if your wait ends first, rerun the same command with `--approval <handle>`. No token yet: `secret request companion.<id> --kind secret --why "<one line>"`, then end your turn.

## HQ (directors and staff)

An atrium HQ director, or a staff member on a run HQ delegated to it, gets atrium's rules each session: what to do and which command does it. **Before an HQ command whose flags or formats you don't know (delegating, hiring, routines and reminders, labels, your dashboard, your short name, secrets), read `references/hq.md`**, or run `--help` on it.

A director's work is filed under initiatives: how a turn gets its initiative, the reply marker that files one and the `atrium initiative` commands are in `references/hq.md`, "Initiatives". When you start one, pick a fitting `--icon` (lucide name or emoji).

## Quick examples

```bash
"$ATRIUM_CLI_PATH" context                              # orient yourself
"$ATRIUM_CLI_PATH" task list --json                     # tasks as JSON
"$ATRIUM_CLI_PATH" task show ATR-12                      # one task by human ID

# Create a task as an agent
"$ATRIUM_CLI_PATH" task create --title "Investigate flaky test" \
  --priority high --source "adapter:claude-code"

# One browser per task: open the first page, navigate it after that, close it when done
"$ATRIUM_CLI_PATH" browser open "http://localhost:3000"          # → paneId
"$ATRIUM_CLI_PATH" browser navigate <pane-id> "http://localhost:3000/settings"
"$ATRIUM_CLI_PATH" pane close <pane-id>

# Start another agent beside you — no --type, so it opens as chat
"$ATRIUM_CLI_PATH" pane create --adapter claude-code --split "$ATRIUM_PANE_ID"

# Message another agent — then end your turn and wait for the reply.
"$ATRIUM_CLI_PATH" agent message <agent-id-prefix> "Can you take the backend half of ATR-12?"

# One-way: you need nothing back, so don't make them reply.
"$ATRIUM_CLI_PATH" agent message <agent-id-prefix> --no-reply \
  "Heads up: I'm refactoring rowMediaMeasurement.ts, don't edit it for now."
```

## Usage-aware work

Read the director pulse's cached limits before pacing work. For the latest recorded
account readings, use `usage query --source quota --measure latest --by account
--split window`; check freshness in the result. `usedPct` remains the historical
peak, not the current reading. Unknown or stale limits are not spare capacity.

Worker report comments and delegation reports carry a `Usage:` line when the
run's spend could be read: estimated API-equivalent dollars, output, cache writes,
cache reads, and fresh input. An absent line means spend is unknown, not zero.
History is queryable with
`usage query --source spend --measure apiValue --by run`; `run`, `size`, `state`,
`agent`, and `model` are available dimensions/filters (see `usage query --help`).
Attribution follows request timestamps through the run's pane segments, including
resumes and linked subagents. Dollars are API-price estimates, not subscription
charges or a share of a subscription limit.

## Task workflow

When atrium launches you against a task, it sets `$ATRIUM_TASK_ID` (the card UUID) and `$ATRIUM_TASK_RUN_ID` (the run bound to this pane) in your shell, and sends an initial prompt. Read the task, do the work, and report progress while still working. Use `set-in-review` only when you are done:

```bash
"$ATRIUM_CLI_PATH" task show "$ATRIUM_TASK_ID" --json   # 1. read details
"$ATRIUM_CLI_PATH" task set-in-review                   # 2. done → ready for review (default)
"$ATRIUM_CLI_PATH" task set-done                        # 3. ONLY if the user said to skip review
```

**Progress without handing back:** post a comment with `task comment "$ATRIUM_TASK_ID" --kind report --source "adapter:<your adapter>" --body "<progress>"` (a long or markdown body: `--body-file <path>`, or `-` for stdin, from atrium 0.394), then run `task report-progress`. The run stays Active and the card stays In Progress; continue working. A director gets progress as a digest, with its next wake or within 20 minutes, so plain progress never interrupts it.

**A question goes through `--question`:** if the report asks the director anything (a decision, an answer, what you need to go on), run `task report-progress --question`. It wakes the director at once. Never bury a question in a progress report without it. If `task report-progress --help` lists no `--question`, your atrium is older: run plain `report-progress`, which already wakes the director for every report. Use `set-in-review` only for a final report when you are done, not for interim updates.

**Your live status on a delegated task** (if `task set-status --help` works): keep your step and progress current at natural milestones, not every step, with `task set-status --step "<current step>" --progress 3/5`. `--progress` takes `n/total`, `45%` or `~60%`. It shows in atrium and never wakes your delegator. To have them decide or answer something, `task set-status --decision "<question>"` wakes them and prints its number; add `--blocking` if you can't go on without the answer, and `--resolve <n>` (or `all`) once it's settled. Keep `report-progress` for a milestone worth a written report (a phase done, a changed plan, a finding), with `--question` if it asks them anything. In a chat, the `atrium_status` tool takes the same fields. If the command is missing or says this atrium is too old, report progress as above.

**Hand back when your work has landed** where the project's rules put it (committed, for most). Don't stay to watch CI, a pusher or a deploy afterwards unless the brief asks; the project's own process owns what happens next. For your own long build or test run, wait on it once (a blocking call or your harness's completion notification), never with a loop that polls its log.

`report-progress`, `set-in-review` and `set-done` read `$ATRIUM_TASK_RUN_ID` by default (override with `--run-id`). `set-in-review` moves the card to the configured review status so the user can approve your changes; `set-done` moves it to completion AND marks the run complete.

**Manual lifecycle** (rarely needed — atrium launches you): `task launch ATR-12 --pane-id "$ATRIUM_PANE_ID" --adapter <name>` (self-launch; `--adapter` required in piped/`--json` mode); `run show <id> --json`; `run complete <id>`; `run resume <id> --pane-id "$ATRIUM_PANE_ID"` (headless pickup of an interrupted run). Discover runs via `run list --task ATR-N` or `--workspace <id>`, with `--state interrupted`.

## Predefining how a task launches (adapter + launch profile)

A task card can carry a **launch config** — the same "Launch" section the create modal shows — so a later one-click Launch (or `task launch`) runs it with a chosen adapter + launch profile, on the right branch, transitioning the right statuses. Set it on `task create` **or** `task update` by passing `--adapter` (its presence attaches the config); everything else is optional and auto-derived.

**Discover the options first** (don't guess names):

```bash
"$ATRIUM_CLI_PATH" adapter list                                  # which adapters are installed
"$ATRIUM_CLI_PATH" launch-profile list --adapter claude-code     # that adapter's profiles (Default marked ★)
"$ATRIUM_CLI_PATH" task status list                              # status ids, if you want to pin them
```

**Bind it:**

```bash
# Pre-bind a new task to claude-code + the "fable" launch profile.
# Review/completion/in-progress statuses auto-derive from the workspace
# columns (same logic as the UI), so you usually only need these two flags:
"$ATRIUM_CLI_PATH" task create --title "Port the parser" --source "adapter:claude-code" \
  --adapter claude-code --launch-profile fable

# Omit --launch-profile to use the adapter's Default profile.
# Add/replace the config on an existing card the same way:
"$ATRIUM_CLI_PATH" task update ATR-12 --adapter codex --execution-mode worktree

# If the card's adapter is limited when it launches, run on these instead.
"$ATRIUM_CLI_PATH" task update ATR-12 --fallback codex --fallback grok
```

- **`--launch-profile` is the HOW** (model / effort / CLI args / env — the launch profile). **`--agent` is the WHO** (a packaged agent's prompt + skills). They're orthogonal — set either or both. The legacy `--profile` flag is **not** the launch profile (it only labels an ad-hoc agent/skill selection); ignore it for launch binding.
- **Which Google login an Antigravity chat uses**: the signed-in Google account. A `GEMINI_API_KEY` can cost money, so a chat uses one only when the launch profile's env sets it, or sets `ATRIUM_ANTIGRAVITY_AUTH_METHOD` to `gemini-api-key`; a key that is only in your shell is left alone. Valid methods: `oauth-personal` (the account), `gemini-api-key`, `agent-platform`; any other value is an error. atrium uses only the chosen one and never switches: a used-up account stops with Google's error, and a missing sign-in asks for one.
- Pin statuses explicitly with `--review-status` / `--completion-status` / `--in-progress-status` (ids from `task status list`); otherwise they're derived by name (`/review/i`, `/done|complete/i`, `/progress/i`) with positional fallbacks.
- `--execution-mode worktree` isolates the run onto a sibling worktree (`--worktree-branch-source existing --worktree-branch <name>` to reuse a branch; the default `new` derives a fresh one at launch). `--merge-target <branch>` makes completion a merge request.
- **Fallback when limited**: `--fallback <adapter>[:<profile>]`, repeated in order (max 8), replaces the card's fallback list; `--fallback-accounts-only` turns it on with no other providers; `--clear-fallback` removes it. None of these need `--adapter`. It applies to every launch of the card (scheduled fires, run-now, `task launch`, the in-app Launch button): before the run starts, if the card's adapter is rate/usage-limited, atrium first tries that adapter's other accounts, then each fallback in order. Unknown limit data never counts as limited, and a run never switches mid-way. When everything is limited, a scheduled run waits for the earliest reset (a card comment says so), `task launch` / run-now fail with a limited error naming it, and the in-app Launch button offers to launch the primary anyway. The run's `launchProfile.launchFallback` records what it skipped and why.
- Bad adapter / profile / status ids fail fast with the valid options listed. Read a card's stored config back with `task show <id> --json` (`launchConfig` field).

## Workspace commands

A workspace defines **named background commands** — its dev server, test watcher, build, etc. — that run in long-lived background terminals. They're the workspace's "Run" surface; you drive them with `workspace-command`, scoped to your workspace (no id needed — it resolves from your pane). A worktree inherits its parent's commands (own definitions win on a name clash).

**Anti-footgun — commands may already be running. Check before you launch.** Don't blindly start a dev server; it may already be up (a stray second one wastes a port and confuses everyone). The flow:

```bash
"$ATRIUM_CLI_PATH" workspace-command list --json              # what's defined + each one's state
"$ATRIUM_CLI_PATH" workspace-command status "Dev Server"      # one command: running / stopped / not-launched
"$ATRIUM_CLI_PATH" workspace-command logs "Dev Server"        # recent scrollback (ring buffer, --tail N)
```

`start` is **idempotent** — if the command is already running it does NOT launch a second instance; it reports the existing one and points you at `logs`. So even if you forget to check, `start` won't double-launch — but reading `logs`/`status` first tells you *why* something's already up.

```bash
"$ATRIUM_CLI_PATH" workspace-command start "Dev Server"       # launch (or no-op if already running)
"$ATRIUM_CLI_PATH" workspace-command restart "Dev Server"     # re-run the line in the same shell
"$ATRIUM_CLI_PATH" workspace-command stop "Dev Server"        # SIGTERM, keep the shell + scrollback
```

Commands resolve by **label or id** (id wins). Flags for every verb: `workspace-command --help` and `workspace-command <verb> --help`.

**Create a command only when the project needs one.** The commands are the project's shared Run menu, and the owner sees every one: use the ones that exist. Add one (`create`) only for a long-lived process people will start and stop again and again, when none exists: a dev build, a web server, a background service. **Never create one for a single task** — a preview, a review server, a one-off build, a benchmark, a test run or an experiment. Run those in your own background shell (or a terminal pane) and stop them before you finish. A label that would carry a card number or your task's name is a sign it shouldn't be a command. If you did create one, `delete` it when your work ends unless the owner asked to keep it.

atrium also injects the live defined-and-running list into your session automatically (at session start, and a terse "already running" nudge before a shell command), so you often already know — but `list`/`status` is the authoritative check.

## Worktrees

To move **this conversation** to a worktree, use `agent move --new-worktree <branch>` (any chat tool). Finish your turn after it schedules the move; an active agent receives a continuation nudge there, while an idle conversation stays idle. Uncommitted changes are copied only when explicitly selected. `agent move --help` explains existing destinations, selected changes, status, and cancellation. See [Moving a session](references/session-worktree-move.md) for the full flow.

Need a git worktree? Use `atrium worktree create --branch <name>` — **never** raw `git worktree add`. The CLI mirrors the New Worktree modal: it runs `git worktree add`, copies `.worktreeinclude` files, runs the parent's post-create commands, and binds a **child workspace** to the new path so it appears in atrium with its own panes and commands. A bare `git worktree add` leaves an orphan atrium can't see (recoverable later with `worktree adopt`, but create it right the first time).

```bash
"$ATRIUM_CLI_PATH" worktree create --branch feature/x           # new branch off the parent's current branch
"$ATRIUM_CLI_PATH" worktree create --branch fix/y --base main   # new branch off a specific base
"$ATRIUM_CLI_PATH" worktree list --json                         # bound worktrees (--orphans to find unbound ones)
```

Without `--from`, the worktree is made in your own (or the active) project's repository. **Working from a plain folder that holds several repositories?** Pass `--from <project id>` to name the one that owns the branch (`workspace list` shows ids).

`worktree create` waits for the include copy, destination verification, and post-create commands. Each post-create command has a 15-minute deadline; expiry stops its process tree and skips the remaining commands. A copy or setup failure exits nonzero and leaves the worktree available for inspection. To continue in the background, use `--no-wait`; the response includes an `operationId` and the target `projectDir`. Check it with `worktree status <operationId>`, or `worktree status <operationId> --wait` to wait for readiness. Create and status waits default to 30 minutes; use `--timeout <seconds>` to change that limit. A CLI wait timeout does not cancel setup: check the same operation before retrying creation. Status includes the phase and copied/total file counts.

A wait retries a lost connection for up to 30 seconds. Operation records are bounded to 256 and expire when the daemon restarts; a restart can leave a partially prepared, unbound worktree. Unknown status is not success. Inspect `worktree list --orphans`, match the reported target path, then use `worktree adopt <path>` to keep it or `worktree remove <path>` to remove it. Inspect incomplete setup before running commands there; adoption does not finish the interrupted copy or setup. Do not create the same worktree again until its state is known.

The copier preserves included empty directories and copies symlinks without traversing their targets. Nested Git repositories and worktrees, special files such as sockets, and entries removed from the source during copying are skipped with warnings. Verification uses copy-time source metadata. A source change is a warning only when the destination matches the new source metadata; a missing destination or another mismatch fails setup. On Windows without symlink privileges, file/junction fallbacks are reported as warnings; links that cannot be carried fail setup. Regular files use APFS clones or Linux reflinks when supported, and normal copies otherwise. If `node_modules` is included with a pnpm, Yarn Berry, or Bun lockfile, create recommends a post-create install using that manager's shared store. This is advice only; it never changes your configuration.

Full surface (`remove` / `forget` / `adopt` / `prune`) via `worktree --help`.

## Notes

Four modes — pick by what you're producing:

- **markdown** — prose the user reads. The default for narrative output.
- **sketch** — hand-drawn whiteboard / diagram (Excalidraw).
- **canvas** — declarative JSON-render UI. Use for structured fields the user fills in and sends back (forms, triage, confirmations), live-streamed multi-section output (dashboards, plans, reviews), or anything markdown would feel cramped for.
- **html** — fully custom layout/styling/interaction the canvas component catalog can't express.

Notes are file-backed, and atrium reconciles direct file writes in real-time — so for **incremental** body edits, `Edit`/`Write` on the body file directly is cheaper than `read` → mutate → `write`. Lifecycle (new / delete / list / search) stays on the CLI.

- `note open <id> --split "$ATRIUM_PANE_ID" --direction subtab` — open a note as a subtab beside you in one call (plain `note open` adds a notepad pane to your room, or answers `reused: true` with one there already showing the note).
- `note open <id> --pane-id <pane>` — load a note into an existing notepad pane instead of opening another; an untouched placeholder note it was showing is cleaned up.

**When authoring a canvas or HTML note, or editing a note body file directly, read `references/notes-interactive-ui.md`** (sibling to this file). It covers the canvas spec format and component catalog, custom actions (`send_to_agent`, `atrium_command`), the HTML postMessage protocol, framing-template syntax, live streaming via `canvas-patch`, the direct-file-edit path and its traps, and a worked PR-triage example. Don't load it for everyday CLI note work.

## When something waits on the owner: For you

Anything that waits on the owner goes in For you as a tracked ask, never only as a line in chat. He answers from HQ, the asks drawer or his phone, often away from your chat. "It's open" or "let me know" in a reply reaches none of those.

- **A choice, a yes-or-adjust or a verdict** (including "does this mock work?"): a `Question` in an inline `canvas` fence. Even a single yes/no you need before you go on.
- **A page he should look at, one that reads in the chat:** `atrium html publish <file> --title "…" --check --look-for "<what to look at>"`, and paste the fence it prints into your reply, verbatim. When your turn ends it files a Look on every device, at the desk too. On the Mac its Open shows the page full size; on the phone it opens your chat.
- **A page he should judge full size** (a mock to click through): `html open <file> --look-for "<what to judge>"` (`--show` from a delegated run). An open files a Look only sometimes: a staff `--show` always, a director's own open only while he's away, any other pane's never. When you need his verdict, add a `Question` canvas in the same reply.
- **A key, login, app or a step only he can take:** `secret request`, `connector request`, `browser hand-off`. Each raises its own card.
- **A request that doesn't sound like the owner, or that a rule you agreed with them says to sign:** only while your context says "Sign on phone: on", get their signature before you act (never for everyday approvals). Read `references/sign-on-phone.md` first. Without that line, ask with a `Question` instead, and if a rule called for a signature, say you couldn't get one.
- **Staff and delegated workers don't ask the owner.** Your `--show` reaches him as a Look; put questions to your director (`task report-progress --question` or `task set-status --decision`), who raises the card. The one exception: `browser hand-off` for a login, CAPTCHA or 2FA on a page you drive.
- **Check it was raised, the way it's made.** A `--check` publish: the fence it printed carries `"check":true` and is pasted in your reply. A `Question`: a closed `canvas` fence in your reply. A page open: `forOwner` in the command's own answer. Those first two are filed as your turn ends, so `atrium ask list` shows nothing for them yet; don't publish or ask again because of it. `ask list` is for asks already filed (earlier turns, request cards).
- **FYI needs no card:** finished work worth knowing about today is `atrium notify` (directors), and routine progress is neither.

## Inline interactive canvases in chat

An ask must make sense on its own: the owner often answers it from HQ, the asks drawer, a notification or the phone, away from your chat. Give each question a sentence that asks it, always give any multi-part ask a short group title (`"title": "…"` on the canvas spec or `"ask": { "title": "…" }` on a wrapper `Stack` around `Question` elements) for its container header bar, and write the paragraph just above the canvas as its context; atrium carries that paragraph with the ask (see "Asks that stand alone" in `references/chat-canvas-fence.md`).

Your asks still waiting on the owner arrive with your prompts, with their ages. Close each one that's settled: `atrium ask done <id>` once you've acted on its answer; for one the owner never answered, `atrium ask close <id>` with `--answered-in-chat`, `--replaced` or `--withdrawn` (no longer needed). A `partial` delivery is part of a form's answers: the questions in its `pending` list are still to come, so the ask stays open. Don't ask them again or close it until its final `answered` delivery, which carries only the rest.

A note isn't the only way to hand the user a UI. In an agent chat pane you can render an interactive canvas **inline in your own reply** — emit a fenced code block tagged `canvas` whose body is a canvas spec, and the transcript renders it live as you type it. No CLI call, no note file, no extra pane. It's the cheapest way to ask for a structured answer mid-turn (pick one of three, approve this plan, tweak these numbers before I apply them) — and the only way to show something markdown can't shape, like a trend as a chart or two screenshots side by side. What the user types is kept and survives a restart, but it lives in that transcript — an artifact that needs its own pane, or that another agent has to read, is still a canvas note.

**Before emitting a `canvas` fence, read `references/chat-canvas-fence.md`.** It covers the fence grammar and reserved flags, a worked example, how to order a spec so it builds well while streaming, how actions route back to your pane, and — the decision worth getting right — when to reach for a fence vs. a canvas note vs. plain markdown. The spec format and component catalog are shared with canvas notes, so `references/notes-interactive-ui.md` remains the reference for both.

When a custom page would show it better (a diagram, a flow, a timeline, a small component, a custom chart, an animation), publish an **HTML page** — pick whichever medium makes the best visual, neither is the default: write an HTML file styled with atrium's theme tokens, check it with `atrium html preview <file>` (look at the PNG), then `atrium html publish <file> --title "…"` and paste the ` ```html render ` fence it prints. **Read `references/chat-html-pages.md` first** — it has the flow, the full token table (`atrium html tokens` prints it with current values), layout rules, and how a page sends an answer back. A page taller than about a screen becomes a card that opens in a pane by itself; publish a full mock or an interactive page with `--pane` to get the same card. To put a page in front of him full size yourself, use `atrium html open <file|hash>` (`--show` from a delegated run; a director relaying a worker's mock opens its hash; a director adds `--look-for "<what to look at>"`, at most 140 characters, the line his For you item shows) and say what to try. When it waits on his verdict, that's a For you card, not "it's open" (see "When something waits on the owner").

## QA Capture bundles (CAP-#)

When the user references a CAP-# (assigns a capture task, drops `CAP-381`, asks you to "look at this recording"), drive inspection through `atrium capture` — `show` for paths + counts, `screenshot --at <sec> [--crop] [--max-edge]` for still frames, `chunk` for motion slices, `list` / `delete`. **Don't shell out to ffmpeg / sips / magick** — atrium ships native AVFoundation equivalents.

**Read `references/capture.md` for the full recipe** (the screenshot/crop/downsample flags, how to correlate `--at` with transcript/event/annotation timestamps, and what not to do).

## Native computer use

For authorized native-app or desktop tasks, use atrium's `computer_*` tools or `"$ATRIUM_CLI_PATH" computer …`. The `computer-use:on` chip arms the pane. If the user explicitly authorizes activating computer use, enable it through atrium's supported UI without asking for the same permission again; separate app and action gates still apply. For web tasks, prefer an atrium browser pane. **Before the first native operation in a turn, read `references/computer-use.md`** for the image/action loop, optional programmatic client, current-image coordinates, verification, recovery and cleanup. Action results can provide the next usable observation; inspect them before choosing more input.

Never invoke `cua-driver` directly, edit computer-use state files, start its daemon yourself, or substitute GUI shell automation. atrium owns daemon lifecycle, exact-process authorization, leases, approvals, cursor/PiP transparency, audit logging, and multi-agent coordination.

## Teaching mode

When a user wants to *learn* atrium — via the in-app **Ask an agent about atrium** launcher, or phrases like *"teach me atrium"*, *"how do I do X in atrium?"*, *"what can atrium do?"* — switch into teaching mode instead of answering flat. **Read `references/teaching-mode.md`** for how to calibrate effort (terminal answer vs canvas journal), run a one-journal-per-session canvas, and pull live docs lazily.

## Authoring atrium skills

When the user asks you to *create a skill*, *save this as a skill*, or *add a skill for X*, you write a new SKILL.md on their behalf with spec-conformant frontmatter. **Read `references/authoring-skills.md`** for the byte-locked frontmatter template, validator constraints, folder/scope rules, the heavy-resources convention, and a worked example.

## Searching past sessions

**Search before you ask.** Before asking the owner anything — or whenever they say "I told you", "remember", or reference a past decision — run `atrium transcript search` and `atrium memory search` first:

```bash
"$ATRIUM_CLI_PATH" transcript search "holiday budget" [--since 30d] [--limit 10] [--json]
"$ATRIUM_CLI_PATH" memory search "holiday budget" --recall --json
```

- `transcript search` searches every chapter of your main chat, your side chats, and your delegated workers' transcripts in one indexed command, newest-relevant first. Each hit prints director/pane, chapter, timestamp, snippet, and the exact `atrium pane read <pane> --around <anchor>` command to open full context. Flags: `--director <slug>` (owner only across directors), `--pane <id>`, `--since <iso|7d|30d|1y>`, `--limit N`, `--json`.

**Your own chat chapters.** A long chat runs in **chapters**: when it moves onto a fresh engine session, usually because it grew long or switched brains, atrium starts a new chapter in the same pane. Its first turn opens with an `ATRIUM ENGINE EPOCH HANDOFF` block: the last chapter's summary, the plan, open tasks and recent user messages, and the commands to look back. Earlier chapters stay readable; carry on as one conversation.

If `pane read --help` lists `--search`:

```bash
"$ATRIUM_CLI_PATH" pane read "$ATRIUM_PANE_ID" --epochs                  # chapters: number, start, turns, brain, summary
"$ATRIUM_CLI_PATH" pane read "$ATRIUM_PANE_ID" --epoch 2 --lines 120     # one chapter; --from-start / --offset work inside it
"$ATRIUM_CLI_PATH" pane read "$ATRIUM_PANE_ID" --search "staging deploy" # every chapter: summaries first, then newest first
"$ATRIUM_CLI_PATH" pane read "$ATRIUM_PANE_ID" --around <@anchor> --lines 40
"$ATRIUM_CLI_PATH" pane epochs "$ATRIUM_PANE_ID"                         # why a chapter did or didn't start; --all for every chat
```

- `--search` is case-insensitive and needs every word in one message (words match inside longer words; tool output isn't searched). Each hit starts with an anchor (`@<chapter>:s<seq>~<hint>`) to pass to `--around`. `--limit` (default 20); `--epoch N` narrows it. A `partial:` line means the read budget (`--budget <MiB>`, default 256) ran out: it says to add `--epoch N` for older chapters, or a bigger `--budget` when the cut chapter was the oldest or the one you named.
- Chat panes only; `--json` works on every form.
- No `--search` in `--help`, or a read that refuses it (an older daemon runs that pane): page your chat with `--from-start` and `--offset`.

**Other sessions.** atrium keeps a local content index of every adapter session on this machine, for recall ("find that session where we fixed the popover") or which sessions touched a file:

- **`atrium edits <file>`** — which past sessions modified a file, recent-first. Flags: `--limit N`, `--session <id>`, `--adapter <name>`, `--since <iso|7d|30d|1y>`, `--json`.
- To point the user at: **Vault search** (the Library's "Search vault…" input; ranked matches with snippets over saved entries) and the **launcher session picker** (the search above the new-room adapter tiles; the full corpus, click to resume).

Index depth, horizon, and per-workspace excludes live under Settings → Vault. Search is local — no transcript content leaves the machine.

## Propagation

This SKILL.md and its `references/` propagate to your local skill dir (`~/.claude/skills/atrium/`, `~/.codex/skills/atrium/`, …) from the `atrium-adapters` sibling repo — atrium re-fetches and hash-gates the writes at every launch. **Don't trigger reinstall yourself** — that's a user action.

Everything beyond this file: **run `--help`.** That's the contract.
