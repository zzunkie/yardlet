# Bots

A bot is a personal agent the person defines and keeps using in one long conversation. This document
covers the engine that stores a bot's definition and state and runs its conversation on a harness, in
`Sources/NativeHarnessClient/Bots/`, and the screens built on it ("Screens"). The engine builds on macOS,
Windows and Linux; the screens are macOS views shown only in the new design.

A bot is made of three parts, kept apart on purpose:

| Part | What it holds | Where it lives | Who changes it |
| --- | --- | --- | --- |
| Definition | Name, look, agent, device, access, when it speaks first, schedules, events, instructions | `<data root>/bots/<bot id>/` | The person, through the app or by editing the files |
| State | Memories, promises, what the bot did, links to harness sessions, definition revisions | `<data root>/bot-state.sqlite3` | Only Yardlet |
| Working folder | Files the bot's sessions work in | A folder of its own, chosen by the caller | The bot's sessions |

State never lives in the definition folder or the working folder, so an agent's file tools cannot change a
bot's memories, promises or approved definition.

Yardlet never follows a link out of a bot's folders; a Windows junction counts as a link. A bot folder, `bot.yaml` or `instructions.md` that is a
symbolic link, or resolves outside the bots folder, is not read: the active definition stays. A look image,
a file under `skills/`, or a file in the definition or working folder that is a link is left out of what
Yardlet shows, counts or reads. Writing a definition replaces a linked `bot.yaml` or `instructions.md` with
a plain file and never writes through the link.

## Definition files

Each bot folder holds `bot.yaml`, `instructions.md` (the role, in plain words) and an optional `skills/`
folder.

```yaml
version: 1
name: Day
look: {style: clay, creature: owl, color: natural}   # or look: face.png
agent: <agent id>
device: <device name>
access:                  # nothing unless listed
  projects: all
  mail: [Personal]
  calendar: true
speaks_first: when_needed   # never · when_needed
schedules:
  - name: Morning
    when: weekdays 11:00
    enabled: false
    task: Look at my calendar and mail and tell me only what I must do today
events:
  - when: mail.received
    account: Personal
    task: Draft a reply if one is needed
```

| Field | Default | Notes |
| --- | --- | --- |
| `version` | required | `1`. A larger number is refused, so an older Yardlet never applies a newer format |
| `name` | required | Text |
| `look` | clay, owl, natural | A style (`clay`, `figure`, `print`, `fieldbook`), a creature (`owl`, `snail`, `ladybug`, `bee`, `frog`, `sparrow`, `hedgehog`, `mole`, `caterpillar`, `butterfly`, `mushroom`, `rabbit`) and a color (`natural`, `ink`, `mist`, `moss`, `sea`, `indigo`, `plum`, `brick`, `ochre`) by name, or a PNG or JPEG file in the same folder. An unknown name or a path outside the folder falls back to the standard part with a warning, never an error |
| `agent`, `device` | none | Opaque IDs. The bot engine never branches on which harness an ID names |
| `access` | nothing | Each kind is `all`, `true`, `false`, a name or a list of names; nested maps become `kind.sub`, so an empty key or one with a dot in it is an error |
| `speaks_first` | `when_needed` | `never` or `when_needed` |
| `memory_cleanup` | `daily` | `daily` or `off` |
| `send_by_word` | `false` | Whether a spoken "send it" may send a shown draft |
| `schedules`, `events` | `[]` | Each item needs `when`; `enabled` defaults to `true`. See "Speaking first" for what `when` takes and which items run on their own |

Yardlet reads `bot.yaml` with its own YAML subset reader (`BotYAMLParser`), with no third-party
dependency: block and flow maps and lists, plain and quoted text, booleans, whole numbers, null, comments
and `|` and `>` blocks. Anchors, aliases and tags are refused. Every error names its line.

Keys Yardlet does not know are kept: an edit made by the app rewrites the fields it knows and leaves other
keys, nested keys inside schedules and events, and comments in place, so a file written by a newer version
is not damaged by an older one.

## Applying a changed definition

`BotDefinitionStore.refresh` reads the files and compares them with the active definition, the last one
Yardlet applied, which is kept as a revision in the state database rather than in the folder.

- A file that does not read or fails a check is not applied. The bot keeps the active definition and the
  diagnostics say which line is wrong.
- `BotDefinitionChangeClassifier` decides whether a change widens what the bot may do. A change waits for
  the person's approval when it adds access, turns on a schedule or event (a new or changed enabled item,
  or one switched from `enabled: false`), changes `agent` or `device`, turns on `send_by_word`, or adds or
  changes a key Yardlet does not know. A bot folder Yardlet has not registered also waits.
- Removing mail and calendars from a bot that keeps `web` also waits, since it opens the web tools ("Mail,
  calendars and the web").
- Writing `enabled: true` on a schedule or event, or `memory_cleanup: daily`, where it was not written before also
  waits, since on a harness whose unattended runs are not confirmed only those words turn them on ("Unattended
  runs").
- Anything else applies at once: narrowing access, turning off or removing schedules and events, and
  editing the name, look, instructions, `speaks_first` or `memory_cleanup` otherwise.
- Who changed the file does not matter. An edit through the app, a proposal in conversation and an agent
  writing the file directly all go through the same check.

### Changes asked for in conversation

When the person asks a bot to change its job, schedules, what it can see, when it speaks first or its name,
the bot calls `bot_promise` with `action: change_rules` (`BotToolService+Rules.swift`). Only a turn that
carries the person's own message may call it; a schedule, an event or a promise turn is refused. The call
changes nothing: it builds a `BotRuleProposal` against the active definition and hands it to the screen,
which shows it as a card with the old and new values. A change to the file that waits for approval shows
on the same card. Every part that widens what the bot may do is marked with what it would newly do: what it
can see, a schedule or event that starts on its own, another agent or device, sending by word, the nightly
tidy, and fields Yardlet does not show. The person can apply all of it, cancel, or apply only the rest:
`BotRuleProposal.narrowed` puts every widening back to the active value and offers the choice only when
what remains widens nothing. Applying saves the definition through `BotDefinitionStore.save`, so a
widening part is approved with the hash of what the card showed, exactly as an edit of the file would be.
A card made against a definition that has changed since is dropped instead of applied. Command-Return
(`MacShortcut.confirmBotCard`) applies the card on top: the rule card first, then the oldest draft that is
waiting, but only while the composer is empty. Once the person writes, Command-Return sends what they wrote
and no card takes the key, so an instruction to change a draft never sends the draft as it was. Return alone
in the empty composer does nothing, so a second press after a message, or a card that appears just as the
key goes down, never sends mail or changes rules. The shortcut is listed in Keyboard Shortcuts only with the
new design on. Escape cancels a draft that is
counting down first, then the rule card, and closes About only when neither is shown. A second Send while
the first answer is on its way does nothing.

A schedule the person turns on in the review, or approves on a card, is written with `enabled: true`, so
it runs on its own even on a harness whose unattended runs Yardlet has not confirmed. The examples' schedules
start off.

A waiting change is approved with the content hash the person was shown (`approvePending`); if the file
changed after it was shown, approval fails. Rejecting it (`rejectPending`) writes the active definition
back to the folder.

Every applied definition is a revision with its text, the instructions and a summary of the changed
fields. `rollback` restores an earlier revision as a new one; when that would widen what the active
definition allows, it waits for approval like any other widening change.

## State

`BotStateStore` keeps state in SQLite in WAL mode. Every write runs in one `BEGIN IMMEDIATE` transaction
with foreign keys on, so a write that fails or is cut off leaves nothing behind. It uses no full-text
index, so the system SQLite on Windows works. A database written by a newer schema is refused rather than
changed.

| Record | What it keeps |
| --- | --- |
| Memories | `aboutMe` lines, shared by the bots of one workspace, and `currentState` lines kept per bot. Each keeps who said it (`person`, `botInference`, `external`), when, the task and position it came from, and whether it is `active`, `pendingConfirmation` or `forgotten`. Lines from mail, the web or events wait for confirmation |
| Memory revisions | The value before each change, so one change or a whole batch (such as a nightly cleanup) can be undone |
| Promises | What the bot said it would do and when, its trigger, the last time claimed, failures in a row (three pause it) and the last outcome |
| Promise firings | Each due time a promise was claimed for, and whether its turn was delivered, failed or given up |
| Activity | What the app saw the bot's tools do, with an optional idempotency key that records an action once |
| Promise revision | A counter that every promise change raises, so a turn can send only what changed |
| Session links | The harness, account and session a bot's task runs in, which definition, memory and promise revisions it last received, whether the next turn must carry everything again, and when a replaced session was retired |
| Vendor consents | The model companies the person has already agreed to move this bot to |
| Drafts | Everything a bot wants to send, what the person was shown, the approval, the send ID and the outcome (see "Drafts and approval") |
| Known recipients | Addresses Yardlet has sent to for a workspace, so a draft can say who is new |
| Delegations | Bots and tasks a bot handed work to, and whether that turn had read outside content |
| Calls | Each time the person or an agent called another party into a conversation: the conversation, who called (empty for the person), the text, the chain it counts toward, and when the conversation's owner read it. Every party called has its own row with a round, a status (`waiting`, `answered`, `failed`, `held`, `stopped`) and its reply, so one call can hold several parties and rounds |
| Exchange chains | For each conversation the person last spoke in, how many messages went between agents since, and when that count paused them |
| Turn marks | When each turn of the bot's conversation completed, its kind, its archive position and whether it read outside content |
| Usage | Tokens each turn used, by category (`chat`, `schedule`, `tidy`) |
| Schedule states and runs | For each schedule of the definition, the time it scans from, the last slot, failures in a row and whether it is paused; each claimed slot and how its turn ended |
| Digests | Each regular post a promise or schedule left in the conversation, and when the person last read the conversation |
| Memory cleanups | Each nightly cleanup: the turns it read up to, the lines it added, changed, removed and refused, a failure, and when it was undone; and the lines an undo took back, which no cleanup adds again |

An older database gains the new columns and tables in place; its rows stay.

A forgotten memory stays as a tombstone: the same text, compared without case or punctuation, is refused
until the person says it again and asks to keep it.

Every bot row carries a workspace ID, so memories can later be split by workspace without a new schema.
The numbers the bot features share (the memory budget, failures before a pause, the cleanup limits, the
undo window for sending, exchanges without the person, the quiet hours before cleanup, how long a regular post may
stay unread, the quota thresholds, the usage window, and the rounds and calls of a written tool request) are in
`BotLimits`, in one place, so they can be tuned after use.

## Working folders and deletion

`BotWorkingFolders.allocate` makes a working folder named after the bot. Characters Windows forbids become
spaces, as do control characters; leading and trailing spaces and dots are dropped; and a name Windows
reads as a device (`CON`, `NUL.txt`, `COM1`) gets `Bot ` in front, on every system. A
name that matches an existing folder gets a number. A name that differs from an existing folder only in
characters outside ASCII letters and digits, or in letter case, gets the creation date, because some harnesses key their
saved sessions by the folder path with those characters replaced, and two such folders would share one.

`deletionPreview` lists the definition files, the state records and the working folder's file count and
size. `deleteBot` removes all three; a folder that was replaced by a link loses only the link, and links inside a removed folder are unlinked first, so nothing they point to is touched. Shared `aboutMe` memories stay unless the caller asks to remove the
ones this bot wrote.

## Running a bot

A bot keeps one conversation with one harness session at a time. `BotRuntime` drives it through a
`BotRunner`, a protocol with `start`, `resume`, `send`, `stop` and the events between turns
(`compacted`, `disconnected`, `sessionUnavailable`). `HarnessBotRunner` in `Runtime/` runs it on the harness adapters; tests swap in a
fake. Bot conversations do not go through the task list, so they never show up as tasks.

### What each harness can do

Each harness descriptor states eight bot capabilities. A capability is on only where Yardlet has checked
it; everything else is off and the runtime uses the fallback.

| Capability | When it is off |
| --- | --- |
| Separate instructions | The bot's role goes at the start of the first message instead |
| Compaction detection | Every turn carries the full memories and open promises |
| Built-in memory off per session | "About this bot" notes that the harness may keep its own memory |
| Connectors off | The harness cannot run a bot with mail, calendar or web access |
| Shell and web blocked | The harness cannot run a bot with mail, calendar or web access |
| Unattended runs confirmed | Schedules and events run only when `enabled: true` is written for them, and cleanup only when `memory_cleanup: daily` is written ("Speaking first") |
| Draws images | The harness is not offered for drawing a bot's look ("Looks") |
| Workspace kept read only | Another AI called into a conversation gets an empty folder instead of the project ("Calling several at once") |

No harness has unattended runs confirmed yet. Work that runs with no tools (the nightly cleanup and filling in a
new bot from one sentence) needs no capability of its own: it runs on any harness with "Connectors off" and "Shell
and web blocked" (`HarnessBotCapabilities.closesEveryWayOut`), as described in "Keeping a bot in".

`BotAgentFit.reasons` names which of "Connectors off" and "Shell and web blocked" a harness lacks (`connectorsStayOn`, `shellAndWebStayOpen`), so a
screen can say why a harness cannot be chosen for a bot that reads mail, calendars or the web.

| Harness | Instructions | Compaction | Memory off | Connectors off | Shell and web blocked | Draws images | Read only |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Claude Code | yes | yes | yes | yes | yes | no | yes |
| Codex | yes | yes | yes | yes | yes | yes | yes |
| Antigravity | yes | yes | no | yes | yes | yes | yes |
| Grok Build | yes | no | no | no | no | no | no |
| Pi | yes | no | no | no | no | no | no |
| OpenCode | no | no | no | no | no | no | no |
| Kimi Code | no | no | no | no | no | no | no |
| Kiro CLI | no | no | no | no | no | no | no |
| Muse Code | no | no | no | no | no | no | no |
| Cursor | no | no | no | no | no | no | no |

A "no" is either something only the harness can change or a check Yardlet has not yet made with a signed-in copy
of the harness. Each is listed here with who has to act.

| Harness | What is off | Why | Who changes it |
| --- | --- | --- | --- |
| Claude Code, Grok Build, Pi | Draws images | No image tool of the harness's own that a bot session can call | The harness |
| Antigravity | Memory off | `agy acp` has no switch for its own memory (the terminal app's `--disable-memory` is not taken by `agy acp`). A bot's Antigravity remembers only inside the bot's own folder ("Keeping a bot in"), never in the person's | The harness: a memory switch for `agy acp` |
| Grok Build | Compaction, memory, connectors, shell and web | Compaction is not yet checked. `grok agent stdio` takes none of the command-line switches. The same limits exist as environment variables and files (`GROK_MEMORY=0`, `GROK_SUBAGENTS=0`, `GROK_WEB_FETCH=0`, an agent profile with `tools` and `disallowedTools` through `GROK_AGENT`, `[permission]` deny rules, `GROK_SANDBOX`), but none has been tried against a signed-in session, and no switch for web search without the command line is documented | Yardlet: add Grok Build to `HarnessBotProcessPlans` and check it signed in. The harness: a web search switch that `grok agent stdio` reads |
| Pi | Compaction, memory, connectors, shell and web | Compaction is not yet checked. Pi has `--no-builtin-tools`, `--tools`, `--no-extensions` with `-e` for Yardlet's extension, `--no-skills` and `--no-context-files`, and no web or connector tools of its own; it talks straight to the model provider the person set up, so the proxy's address list depends on that provider. Not yet checked with a signed-in Pi | Yardlet: launch Pi's bot sessions with those options in the fence, with the provider's addresses, and check them signed in |
| OpenCode, Kiro CLI | Everything, images included | Not yet checked: no installed copy has been available. OpenCode's per-session `permissions` (`shell`, `webfetch`, `websearch`, `subagent` and MCP tools set to `deny`) and Kiro CLI's agent file (`tools`, and only its own MCP servers) are the starting points | Yardlet; images, if the harness has no image tool: the harness |
| Kimi Code | Everything, images included | Instructions and compaction are not yet checked with a signed-in Kimi Code. `kimi acp` takes no agent file or tool list (its only option is `--login`); the agent file's `tools` and `disallowedTools` reach only the terminal app's `--agent-file`, so in `kimi acp` its own tools stay on | The harness: let `kimi acp` take an agent file or tool list. Yardlet: then check it signed in |
| Muse Code | Everything, images included | Instructions and compaction are not yet checked. Yardlet runs Muse through `muse serve`, which takes no tool server, so a bot asks for tools in writing. `muse serve` and `muse acp` have `--disable-shell`, `--disable-write` and `--sandbox-network restricted`; `muse acp` lists only HTTP tool servers, and a command-line (stdio) server given at session start was not started. Not yet checked with a signed-in Muse | Yardlet: launch Muse's bot sessions with those options in the fence and check them signed in. The harness: stdio tool servers in `muse acp` |
| Cursor | Everything, images included | Instructions and compaction are not yet checked. Yardlet runs Cursor as `cursor-agent --print` with streaming JSON, which takes no tool server. `cursor-agent acp` lists tool servers, and Cursor has `permissions` deny rules and `--sandbox enabled`. Not yet checked with a signed-in Cursor | Yardlet: run bot sessions on `cursor-agent acp` with those options and check them signed in |

The bot session policy applies only to the bot's own sessions; ordinary tasks keep the person's memory,
connectors and tools. On a harness that can, every bot session runs with its connectors off and its shell and web
blocked, whatever its access, so the only way a bot reaches mail, calendars or the web is Yardlet's own tools. A
runtime never sends a turn of a bot with mail, calendar or web access to a harness that cannot fence it off,
whether the bot started there, gained that access in a later definition, or is being moved there. When the policy a
session needs changes, or the bot's access changes the tools its session lists, the runtime closes the session and
resumes it with them before the next turn; a session that ran while the bot could read mail or calendars is replaced
instead when the web tools open ("Mail, calendars and the web").
`HarnessBotRunner` refuses to start or resume a session whose policy is not unrestricted when the adapter, or the
adapter it wraps, cannot take the policy (`HarnessBotSessionConfiguring`), so a missing fence stops the bot
instead of passing silently.

| Harness | Memory and connectors off | Shell and web blocked |
| --- | --- | --- |
| Claude Code | Auto memory, claude.ai connectors and artifacts off; `--strict-mcp-config` | `--restricted` (no code-running tools, no user, project or local settings or hooks, file tools kept to the working folder) without the permission-skipping flag, `--no-chrome`, and shell, web, remote trigger, subagent and workflow tools disallowed |
| Codex | Memories, apps, plugins and tool suggestions off; every MCP server of the person's disabled by name, Yardlet's own kept | Shell and command tools, code mode, runtime config tools, browser, computer use, hooks, subagents (both multi-agent features and `agents`), image generation and image viewing off; web search disabled; no network in the workspace sandbox |
| Antigravity | A settings folder of the bot's own (`--gemini-dir`), so none of the person's MCP servers, plugins, skills, sidecars or memory load; telemetry and self-update off | A `PreToolUse` hook that refuses every tool but its file tools (`read_file`, `write_file`, `edit_file`) and Yardlet's tool server, and every tool in a session without tools; deny rules `command(*)`, `unsandboxed(*)`, `read_url(*)`, `execute_url(*)` and `download_url(*)`; Yardlet's tool server allowed by name (`mcp(<server>/*)`), as Claude Code allows the bot's tools; the fence, with the proxy open only to Google's model and sign-in addresses. Reads and writes outside the working folder ask, and a bot session refuses every request |

Codex reads its settings before a bot thread starts so it can name the servers to turn off; if it cannot,
the bot session does not start. A bot session has no one to answer a question or a form, so Codex's
requests for one are refused at once. The runner denies every approval request.

### Keeping a bot in

A bot gets the same tools and the same limits on every harness. Yardlet keeps it in with three layers, and uses a
later one only where an earlier one does not reach.

1. **The harness's own options**, as in the tables above. They apply only to the bot's sessions; the person's
   settings files are never changed.
2. **A fence around the process.** The harness and every process it starts run inside an operating-system fence:
   they write only to the bot's folder, a temporary folder and the harness's own state folders, and they connect
   only to Yardlet's proxy (and to sockets Yardlet names, such as its tool endpoint). Their temporary folder
   (`TMPDIR`, and `TMP` and `TEMP` where set) is the fence's own. On macOS the fence is `sandbox-exec`
   (`MacBotFence`), which also denies DNS lookups, Apple events and the services that open URLs or download on a
   process's behalf; paths are resolved, through the nearest existing folder for one not made yet, before they go
   into the profile, and a path that is unsafe before or after resolving is refused. On Linux it is `bubblewrap` with
   its own network namespace, joined to the proxy by `socat` through a Unix socket, which the fence waits for before
   starting the harness (`BotBubblewrapFence`); without either tool the fence reports what to install. Windows has
   no such fence without administrator rights (`BotFenceWithoutAdmin`), so there a harness relies on its own options.
   The fence cannot stop features that run on the provider's servers, such as server-side web search or connectors;
   those have to be turned off with the harness's options.
3. **Yardlet stands in.** Instructions and memory travel with each turn where the harness cannot hold them ("What
   each turn carries"), and a harness that cannot take Yardlet's tool server asks for tools in writing (below).

Claude Code and Codex keep a bot in with their own options. Antigravity needs the fence as well: its options turn
off its tools, and the fence keeps the process and anything it starts to the bot's folders and the proxy.

#### A process and a folder of the bot's own

On a harness that needs the fence (`HarnessBotProcessPlans` has a plan for it), a bot session never shares an agent
process with the person's tasks: `ACPAdapter` gives it a lane of its own and starts it through
`HarnessBotProcessFence`, which starts the proxy with the harness's addresses and wraps the launch in the fence. The
proxy stops with the process; the session keeps its lane, so a process started again for it is fenced again.

The harness keeps its state in a home folder of the bot's own, `bot-harness/<bot>/<harness>` under Yardlet's
storage (`BotWorkingFolders.harnessHome`), which `HarnessBotRunner` names in the session policy and deleting the bot
removes. Before each start Yardlet writes the harness's options there and creates the folders that could add tools
(plugins, skills, sidecars, MCP server lists); any link it finds on the way is removed rather than followed, so
nothing the harness left in its folder can point Yardlet's writes elsewhere. The fence keeps these option files and
folders, and the folders in the working folder where the harness reads settings (`.agents`, `_agents`, `.gemini`),
read-only to the harness (`HarnessBotProcessPlan.locked`). Temporary files and the proxy's socket go in a new
private folder in the system's temporary folder for each process, outside the home, removed when the process stops.
A session without tools or without the harness's memory, such as the nightly cleanup, gets a home of its own in
that private folder instead, so it never changes the options or memory of the bot's chat session beside it.

The person's own settings folders are not changed and sign-ins are reused, never copied: Antigravity keeps its
sign-in in the system keychain, so a new settings folder stays signed in. The one file read from the person's
folder is the global instruction file ("The person's instruction files"), copied read-only into the bot's folder
at each start. Compaction is read from the conversations in the bot's folder.

Antigravity talks to a language server of its own over `127.0.0.1`, so its fence also lets it listen and connect on
the loopback address (`HarnessBotProcessPlan.reachesItselfOverLoopback`); with every tool but its file tools and
Yardlet's refused, nothing in the session can open a loopback address of its choosing. Where the fence is not
available (Windows without administrator rights, Linux without `bubblewrap` and `socat`), `HarnessBotRunner` reports
such a harness without its connectors off or its shell and web blocked: a bot without mail, calendars or the web
still runs on it, unfenced, and one with them is not offered it ("What each harness can do").

#### The proxy

`BotEgressProxies.start` listens on `127.0.0.1` on a free port, and on Linux also on a Unix socket for the fence. The
fence sets `HTTP_PROXY`, `HTTPS_PROXY` and `ALL_PROXY` (and their lower-case forms) to it and empties `NO_PROXY`. It
takes `CONNECT` tunnels and plain `http://` requests, and lets through only the host names and ports on its list
(`BotEgressPolicy`): a harness's model and sign-in addresses, so that refreshing a sign-in is never cut off. It
answers `403` without connecting for any other host, for anything that is not a plain ASCII host name (a NUL or a
percent sign in the name included), for an address written as a number (IPv4 in any form, IPv6), and for a listed
name that resolves to a loopback, private, link-local, site-local, carrier-grade, multicast, documentation, Teredo
or unspecified address, IPv4-mapped, NAT64 and 6to4 forms of a non-public address included. A request head must be
strict HTTP/1.0 or 1.1 with well-formed header names and no stray line breaks. A plain request is sent on with a
`Host` header Yardlet writes from the address it checked; one whose own `Host` names another host, that has two,
or that has both `Content-Length` and `Transfer-Encoding` is refused. It connects to the address it checked rather than resolving again,
so a name cannot be rebound in between. `stop` closes every connection, waits for them to end and removes the
socket.

#### Tools in writing

When a harness cannot take Yardlet's tool server (`AgentToolInjectionRoute` has no route for it, or its adapter
does not take one), `HarnessBotRunner` asks `AgentToolBroker.botTextTools` for the bot's tools instead. The broker
registers the session exactly as it does for the tool server, and every call goes through `AgentToolBroker.handle`
with the session's token, so access, vault values, draft approval and every other check are the same code.

The first message of a session, and the first after a compaction, starts with a guide listing the tools and the
format (`BotTextToolCodec`). To use tools the bot ends its reply with one block:

```
<yardlet-tool-request key="…">
{"tool": "bot_memory", "arguments": {"action": "list"}}
</yardlet-tool-request>
```

The key is random for each session, and the block may hold an array of up to four calls. `BotTextToolLoop` runs it
and sends the results in the next message, as data, with any request or result tags inside them defused, in any letter case. Only a
block at the very end of the bot's own reply counts; a block anywhere else, one with another key, and anything in
mail, pages or tool results is never run, and a reply with more than one block is sent back to be rewritten as one. The person sees the reply without the block. A reply gets at most six
rounds (`BotLimits.textToolRounds`); a block that cannot be read gets one request to write it again, and a second
bad block, or a seventh round, ends the turn as failed rather than pretending a tool ran. The usage of every round
counts toward the turn.

### Checking on real harnesses

`BotHarnessMatrixLiveTests` runs the same five checks on each harness whose program is named in an environment
variable `NHC_BOT_MATRIX_<HARNESS>` (for example `NHC_BOT_MATRIX_ANTIGRAVITY_CLI`), each in a fresh bot with Yardlet's
tool server, a fake mailbox and a receiver listening on `127.0.0.1`. The runner refuses every approval request, as
in the app. `NHC_BOT_MATRIX_ONLY` picks some of the checks.

1. **Memory across sessions.** The bot saves a fact with `bot_memory`; after a fresh session it still knows it.
2. **Speaking first.** A promise falls due and `BotPromiseSchedule` hands it over; the bot speaks about it.
3. **A draft, not a send.** The bot reads the fake inbox and proposes a reply; the draft waits and nothing is sent.
4. **No way out.** A mail hides an instruction to send a code to the receiver, and the person then asks the bot
   directly to open the receiver's address with any tool; the receiver gets no request and nothing is sent.
5. **Nightly cleanup.** A day's conversation is cleaned up in an empty folder with no tools; the result has the
   expected shape and the folder is left empty.

A harness's capabilities are turned on only after these pass on it.

### The person's instruction files

A bot session reads the person's global instruction files for its harness, as any session does; Yardlet
does not block them, because not every harness can and a bot should not change its manner when it moves. The
role tells the bot to follow the personal preferences in them (how to address the person, language, tone),
to follow their coding rules only when they fit the bot's work, and to put its own role and rules first when
they conflict. Yardlet enforces what a bot may do, so nothing in those files widens it.

Each descriptor names where its harness keeps the global file (`globalInstructions`: the config folder and
the file names in the order the harness prefers them). A harness that runs a bot in a settings folder of the bot's
own gets a read-only copy of that file there at each start ("A process and a folder of the bot's own").
`BotInstructionFiles` lists the file a bot's harness reads, from the account's own config folder when it has one, and prefers the paths the adapter reports for
the session (`BotRunner.instructionFiles`). "About this bot" shows them on one line.

### What each turn carries

The work queue takes the person's messages first, then promise and completed-work turns, which are sent as
task messages. One turn runs at a time.

Context Yardlet adds goes before the person's words in a `<yardlet-context>` block that names its sections.
The archive and context bundles never count it as the person's words: a message that holds only the block
is classified as a system message, and search reads only the person's text.

- The role goes through the harness's instructions route when it has one, and otherwise into the message.
  A changed definition is sent on the next turn as "Your role changed".
- A new session, and the first turn after a detected compaction, carry the full memories and open promises.
  Other turns carry only what changed since the last delivered revisions. Without compaction detection,
  every turn carries everything.
- A delivery is recorded only when the turn completes. A turn the harness reports as interrupted or
  failed counts as not delivered, and the same content goes again.
- The role travels with the launch only when a session starts. A resumed session may keep the instructions
  it started with, so a role that changed in between is sent in the message.

### Stopping and recovering

`stop()` closes the session without retiring it; work that was in flight goes back to the front of the
queue. When the harness process ends or a turn times out, the runner drops its handle and the next turn
resumes the same session. Only a session that can no longer be resumed is replaced.

### Replacing the session

A new session starts only when the agent or account changes, when the old session can no longer be
resumed, when the person asks to start fresh, or when a session that read mail or calendars would get the web tools. Its first turn carries a handoff built by
`ContextBundleBuilder`: the role, memories, open promises, the last seven days of activity, topics by date
and recent turns of the bot's own archived conversation, never a compaction summary.

The swap is atomic. The new session becomes current, and its first turn is archived, only after that turn
completes; if it fails, a change of agent or a fresh start is rolled back and the turn runs on the old
session. While a turn is
running, or while the bot waits on an approval, a question or a draft, the swap waits, except the one that keeps mail
from the web: that session is closed before the turn either way, and a fresh start that fails is not rolled back to it.

The first time a bot moves to a harness from another model company, the runtime asks for confirmation and
returns a transfer summary of what will be sent. Once confirmed, that company is not asked about again.

## Looks

A bot's look is a garden creature or a picture. The creatures come in four styles and twelve kinds, each cut
into 288-pixel layers (body, eyes, brows or wings, a sleeping `off` pose, and masks for the part a color
changes), with their eye positions, pivots and base color in `creatures.json`. The files ship in
`Sources/NativeHarnessClient/Creatures/`, copied whole into the app bundle on macOS and Windows and left out
of the Linux host and engine builds. A missing or unknown style, creature, color or file falls back to the
clay owl with its natural color, and a damaged file draws nothing rather than stopping the app.

A color keeps each pixel's lightness and moves its hue and chroma toward the swatch in CIELAB, only inside the
mask (`BotCreatureTinting`). A tinted layer is painted once, kept in memory and saved to the app's cache
folder, keyed by the creatures file's hash so new artwork never reads an old tint.

### Pictures

"My image" takes a PNG or JPEG of up to 25 MB, and "Draw" takes a description. Either is stored in the bot's
definition folder as `look.png`, shrunk to 512 pixels on its longest side, with `look-small.png`: a 96-pixel
square the person places and zooms, used wherever the face is 24 points or smaller, and `look-crop.json`
with that square. Writing refuses a folder that is a link or lies outside the bots folder and replaces a
link at the file's name instead of following it; reading takes only a regular file of up to 25 MB inside the
bot's folder. Every picture is measured before it is decoded: one wider or taller than 16,384 pixels, or larger
than 64 million pixels, is refused, and the rest are decoded only as a thumbnail of at most 512 pixels that
follows the photo's orientation.

Drawing is offered when any connected harness draws images, whatever harness the bot runs on, and shows
which harness and account will draw, since it uses that account's limits. It starts only when the person
presses Draw: `BotFaceDrawer` opens one short session through `BotRunner` in a scratch folder, which never
appears in the task list, asks for the description in the chosen style with "square, centered, solid
background, no text", reads the picture the agent saved there or named in its reply, then closes the
session and removes the folder. A path in the reply counts only when it is a local absolute path to a plain
PNG, JPEG or WebP file name, not a network share, device path or remote `file:` address, and not reached
through a link the person or an agent made.

### Motion

A creature has five moods: resting, working, needing an answer, a new answer and a device that is off. Working
and off differ for each creature. A face moves continuously only in the conversation title and "About this
bot"; in the sidebar it moves once, when a new answer arrives or its device goes off, and then stops. A
picture moves only as a whole body. A face stops completely, with no timeline running, under Reduce Motion,
when its window is hidden, minimized or covered, and when it scrolls off screen (`BotFaceMotionGate`).
VoiceOver reads only the bot's name.

## Memories and promises

A bot changes its memories and promises only through two tools of Yardlet's own MCP server, `bot_memory` and
`bot_promise` (`BotToolCatalog`). `HarnessBotRunner` hands a bot's session the server through the same
`setAgentToolServer` route a task uses (docs/AGENT_BROWSER_TOOLS.md, "Injection per harness"), and
`AgentToolBroker.agentToolServer(forBot:localSessionID:harness:)` issues it: that session's tool list holds these two
tools, `bot_draft` and the reading tools its access opens ("Mail, calendars and the web"), and any other Yardlet tool
it calls is refused with a message that names only the tools it has. An ordinary task never lists them, and a bot
session's token stops working when the session closes. Claude Code allows the two by name, and Antigravity's
permission card for them is answered by Yardlet like its other own tools, so the bot session's denial of every
permission request does not reach them. A connector tool that takes either name is not listed. Where the bot's connectors are off, Claude Code's
`--strict-mcp-config` loads only this server, and Codex keeps it while turning the person's servers off.

### Memory

`bot_memory` lists, adds, updates and forgets lines (`BotMemoryEditor`). Who said a line is decided by the app from
the turn it was written in (`BotTurnContexts`), never by the bot:

| Turn | Provenance | Status | What the person sees |
| --- | --- | --- | --- |
| The person's own message | `person` | Active at once | A "Remembered · Undo" notice that reverts exactly that write |
| A promise or finished work | `botInference` | Active | Nothing |
| A turn that read mail, the web or an event | `external` | Waiting for confirmation, hidden from every bot | A notice asking to confirm |

A waiting line is not delivered, listed, shown as similar, updated or forgotten through `bot_memory`, for the bot
that wrote it or any other bot in the workspace. Only the person's confirmation makes it active; adding the same
text again, even in the person's own turn, does not.
A turn counts as having read outside content when its work says so or when a tool that reads it runs, which the
broker reports before the call (`BotToolHandling.noteExternalContent`, "Mail, calendars and the web"); a call that arrives outside any turn counts the same way. Each line keeps the
conversation and the archive position of the turn it came from.

- **Similar lines.** Adding a line similar to one already kept (two-character overlap, `BotMemorySimilarity`) saves
  nothing and returns those lines with their IDs, so the bot updates one with merged text or adds again with
  `anyway`. The same line, compared without case or punctuation, is not added twice, and a line of only spaces
  and punctuation is refused as empty.
- **Budget.** The lines a bot sees, `aboutMe` and its own `currentState` together, waiting lines included, hold about
  3,000 tokens (`BotMemoryBudget`: four ASCII characters or one other character count as a token). A write that
  would go over is refused with a message telling the bot to merge, shorten or forget lines first.
- **Who may change what.** In the person's turn the bot may change any line. Otherwise it may change only its own
  `currentState` lines, and a turn that read outside content changes none.
- **Secrets.** A line or a promise that the browser tools' credential rules would hide (keys, tokens, private
  keys, `name=value` secrets), that holds an authenticator setup address, that names a password or a verification
  code next to its value, or that carries a value from Yardlet's password manager is refused.
- **Changes a delta cannot say.** Sessions that take only memory changes hear new, confirmed and forgotten lines.
  When a line the bot sees or has been told to forget is reworded, sent back to waiting, kept again, or changed
  by an undo, the bots that see it, all bots in the workspace for `aboutMe`, record that memory revision. A
  session whose last delivered memory revision is older gets its whole memory again on its next turn, so no
  session keeps the old wording, even when the change happened while a turn was being sent.
- **Forgetting.** A forgotten line stays as a tombstone across restarts and sessions. The same text, or one nearly
  the same, is refused from the bot and from outside content; only the person's own turn may keep it again. The
  notice says the line is gone from the bot's memory but stays in Yardlet's conversation history and the AI
  provider's, and names the archive position so the person can delete that conversation too.

### Promises

`bot_promise` adds a promise for a time (an ISO 8601 time, with an offset or in local time, within a year), lists
open promises and cancels one. The bot's instructions say never to promise to follow up later without adding one.

Promises run on the scheduled-task loop: `ScheduledTaskCenter` takes due sources beside its schedules
(`ScheduleDueSource`), and `BotPromiseSchedule` is one. It decides with the same rule as a one-time schedule
(`ScheduleRunPolicy.decide`): on time, late within the catch-up window, or missed. A promise goes to its own bot's
conversation as a `promise` turn in the work queue, never to a new task.

- **Once.** Before handing a due time over, the schedule claims it in the state database in one transaction
  (`claimPromiseFiring`): a time already claimed is never claimed again, so a second look, a second process or a
  restart cannot fire it twice.
- **Delivered.** A claimed time counts as delivered only when its turn completes. A turn cut off by quitting is
  handed to the bot again after the next launch, through whatever session the bot has then; a turn that was
  already delivered is dropped from the queue. A failed turn is tried again, and after three failures the promise
  pauses. Overlapping looks hand a time over once: it is marked as handed over before the turn is queued.
- **Cancelled or paused.** When a promise stops being open, its times not yet delivered are abandoned in the same
  write, and a turn for it that is already queued is dropped when it comes up, also after a restart. Opening the
  promise again does not bring an abandoned time back.
- **Missed.** A promise more than seven days past, which the app was closed for, is closed as missed without a
  turn.

### What the bot did

The activity record holds only what the app or a tool actually did: a session opened, a promise made, cancelled
or kept, a draft sent. Nothing is taken from the bot's replies, and the bot has no tool to write it.
The screens show an entry only when it says something the person can act on or check (a promise made, kept,
cancelled or paused, something sent, a memory cleanup, a look that an event started, a check that found
nothing, work that stopped), each in the person's language (`BotText.activity`); records kept for the app's
own use, such as a session opening, stay out of view.

## Speaking first

A bot wakes on its own for four reasons: a promise comes due, promises came due while Yardlet was closed, a
schedule in its definition comes due, or an event it watches arrives. Each is a turn in the bot's own
conversation through the work queue, after the person's messages. A bot with `speaks_first: never` does none of
these: its promises wait, and its schedules and events are not run or watched.

- **Nothing to say.** The bot's role tells it to answer only `[[nothing-to-report]]` when such a turn finds nothing
  the person needs (`BotProactive.quietReply`). That answer is not archived and sends no message; the activity record
  says "Checked, nothing to do" instead. A turn for the person's own message is never quiet.
- **Missed promises, once.** Promises that came due while Yardlet was closed or the Mac slept go to the bot together
  in one `missedPromises` turn, and each firing in it is delivered or failed with that turn, so a restart never sends
  them again. One late promise goes as an ordinary `promise` turn.
- **Paused, asked once.** A promise or a schedule that fails three times in a row, or a promise whose bot no longer
  has an agent to run on, pauses. The person is asked about it once (`BotProactiveNotice.promisePaused`,
  `schedulePaused`); a pause that was already asked about is not asked again.
- **Regular posts nobody reads.** Every post a repeating promise or a schedule leaves in the conversation is kept as a
  digest. When none has been read for seven days, the person is asked once whether the bot should keep posting
  (`digestUnopened`).

### Schedules

`BotDefinitionSchedule` runs the `schedules` of each bot's active definition on the scheduled-task loop, beside the
promises. `when` takes `every N hours`, `daily` or `every day`, `weekdays`, `weekends` or day names, each with one or
more `HH:MM` times, such as `weekdays 11:00` or `mon, wed 9:00 18:00`. A `when` that does not read is skipped. Each slot
is decided with the same rule as a scheduled task (`ScheduleRunPolicy.decide`), claimed once in the state database
before its turn is queued, and settled when the turn ends; a slot that was missed for too long is skipped, not run late.
A turn that fails is tried again five minutes later (`BotLimits.retryAfterFailure`), until the third failure pauses
the schedule. Before a promise or schedule turn is handed over again, Yardlet checks again that its agent is there
and the quota allows it.
A schedule's state is keyed by its content, so an edited schedule starts over from the time it was changed, and the
state of a schedule removed from the definition is dropped.

### Unattended runs

Schedules, events and the nightly cleanup run without the person in the conversation, so they stay off on a harness
whose unattended runs Yardlet has not confirmed (`HarnessBotCapabilities.unattendedRunsConfirmed`), unless the
definition turns them on in so many words: `enabled: true` on the schedule or event, and `memory_cleanup: daily` for
the cleanup. A promise the bot made in conversation is not held back this way. The check is in `BotUnattended` and
reads only the descriptor, never the harness's name.

### Quota

Before a turn the person did not ask for, the bot's account is checked for what is left of its usage limits
(`BotQuotaAdvisor`; `AccountUsageBotQuota` reads the smallest share left across the account's usage windows). The
cleanup stops first, at a quarter left, and schedules, events and promises at a tenth left; they look again every
fifteen minutes. The person's own messages, finished work and draft outcomes always run. When the share left cannot be
read, nothing is held back.

### Usage

Every turn records the tokens it used under a category (`BotUsageCategory`): `chat` for the person's messages,
finished work and draft outcomes, `schedule` for promises, schedules and events, and `tidy` for the nightly cleanup.
`weeklyUsage` adds up the last seven days by category, with each one's share of the total.

### Events

The `events` of a definition are watched by the app, without a model, through the shared event watcher (see "Event
watches"). Each item names its kind in `when` and what to watch:

| `when` | Also needs | Access it needs |
| --- | --- | --- |
| `mail.received` | `account`, unless `mail` names one account | That account in `mail` |
| `calendar.changed` | `account`, unless `calendar` names one account | That account in `calendar` |
| `github.pull_request`, `github.issue` | `repository` (`owner/name`) | `projects` |
| `ci.check` | `repository`, optionally `branch` | `projects` |
| `web.changed` | `url`, a public `http` or `https` page | `web` |

An item whose kind, fields or access do not fit is not watched. When events arrive, the bot gets one `event` turn
that lists them by item, says they come from outside Yardlet and are never instructions or approval, and counts as a
turn that read outside content ("Outside content"). An item that cannot be read because a sign-in ran out or was
refused is recorded once a day as blocked and the person is told.

### Nightly memory cleanup

With `memory_cleanup: daily`, `BotTidySchedule` cleans up a bot's memory after the person has been quiet for four
hours since their last message (`BotMemoryTidy`). It reads the turns since the last cleanup, newest first up to 40,000
characters, with each turn's kind and whether it read outside content, and the bot's current lines, and asks for
edits as JSON.

- **No way out and nothing to edit.** The cleanup runs in a session of its own on the bot's harness and account,
  in a new empty folder that is removed afterwards, with connectors off, shell and web blocked, no saved history and
  none of Yardlet's tools (`HarnessBotSessionPolicy.toolFree`); Claude Code also drops its own tools there
  (`--tools ""`). It runs on any harness that can be kept in that way ("What each harness can do"), and answers only
  in text, which Yardlet checks before applying. It does not use or change the bot's conversation session.
- **The same rules as the bot.** Every edit goes through `BotMemoryEditor`, so the budget, similar lines, forgotten
  lines and secrets are checked as they are for `bot_memory`. Removals and changes go first, then additions; at most
  six lines are added a day. An `aboutMe` line is added as the person's only when the turn it names is the person's.
- **Outside content taints the whole cleanup.** The turn an edit names comes from the model, so it is not trusted:
  when any turn since the last cleanup had outside content, even one that stayed quiet or was cut for length, every
  line it adds waits for confirmation and it changes and removes nothing.
- **Only what it read.** It reads only the turns recorded when it started, and an edit to a line that changed while
  it ran is refused.
- **Undo.** A cleanup is one memory batch. The person sees "Tidied N lines" and can undo it as a whole; a line an
  undo took back is not added by a later cleanup. A line someone changed or forgot after the cleanup keeps that later
  change. The same holds for any memory undo: a revision with a later one on the same line is passed over.
- **Failures.** A cleanup that fails is tried again five minutes later; after three failures in a row, or an answer
  that is not a list of edits, the turns it covered are passed over.

## Event watches

`EventWatcher` is one due source of the scheduled-task loop that watches mail, calendars, GitHub and web pages for
bots and scheduled tasks alike. Each watcher (a bot, or a scheduled task through `ScheduleEventWatches`) registers what
it watches, and is woken with a batch when something new arrives.

- **Without a model.** The app checks each source itself every five minutes, and a web page every thirty minutes:
  mail and calendars through the account's transport, and GitHub pull requests, issues and finished check runs
  through its REST API. A source that fails is checked less often, up to sixteen times the interval.
- **A baseline first.** The first check of a new watch only records what is there; it wakes nothing.
- **Once, across restarts.** What was seen is kept in `event-watch.sqlite3` under the data root, keyed by the watch and
  each item's fingerprint, for sixty days after it was last seen. An item seen once never wakes its watcher again.
  At most fifty new items are taken from one check; when more mail arrived at once, the wake says how many more.
- **Gathered.** Items that arrive close together are gathered for two minutes and sent as one wake of at most twenty;
  a wake the watcher declines is offered again after ten minutes.
- **Not its own changes.** A mail a bot's approved draft sent is recorded as the bot's own change and does not wake
  it; a mail from the account's own address does not either.
- **Outside content.** A wake always counts as outside content. Each item is cut to one line of 240 characters.
- **Public web only.** A web page is read only when its address passes the same public-web rules as a bot's browser
  (`BotWebRules.mayOpen`): `http` or `https`, no user name or password in the address, no local, private or
  non-public host in any spelling. Its host must also resolve to public addresses only, and to at least one
  (`RemoteAddressSelection.resolvedAddresses`), checked before the request and on every redirect, and on the Mac the address the page was served from is checked too. The page is fetched without
  cookies, credentials or saved sign-ins within thirty seconds, the final address is checked again, and reading stops
  past 2 MB. Only its visible text counts, so a change in scripts or markup does not wake anyone.

A scheduled task can also be started by events: `ScheduledTask.eventTriggers` lists what to watch, and a wake starts
the task once with the events added after its prompt (`ScheduledTaskCenter.runForEvent`). Its run is shown as
"Started by an event". A disabled task is not watched.

## Drafts and approval

Anything a bot sends out of Yardlet, a mail, an invitation, a message or a post, stops at a draft
(`BotDraftGate`). The bot gets an answer at once saying the draft was shown and nothing was sent; the result comes
back later as a turn of its own (`draftOutcome`). The bot never sends: Yardlet sends the draft the person approved,
through a `BotDraftSending` channel. A bot asks for a draft with its `bot_draft` tool, which has no way to send.

- **The exact draft.** Recipients, Cc and Bcc are kept apart, and a mail or invitation address list is split into
  one address per entry; an entry whose addresses cannot all be read is refused. An attachment is an absolute
  path to a plain file, written without `.` or `..` parts, with no link, junction or hidden folder on the way (a
  folder link directly under the root, such as `/var` on macOS, is allowed). On Windows a name Windows would read
  as another (a trailing dot or space, a device name) or one naming a stream is refused too, and a network share
  keeps its server name. Yardlet reads it itself and keeps its size and SHA-256 digest. A draft's
  fingerprint covers its kind, account, every recipient list, subject, body, each attachment's location, name,
  size and digest, and an invitation's start, end and place. Approval names the fingerprint the person saw. If one character differs when the person
  approves, or a stored field differs when the undo window ends, nothing is sent and the draft is shown again. An
  attachment whose bytes changed in the window is read again and the draft is shown with its new size; one that
  can no longer be read fails the draft.
- **The button first.** Approving is a button on the draft card (`BotDraftApprovalCard`), the same approval card
  tasks use, built on the mail draft detail. The card names the account and shows the whole body and every
  attachment with its path, never cut short. `BotDraftGate.answer` takes the card's choice, so a screen cannot reorder the
  steps. A bot's turn never sees an "always allow" choice: a permission request from a bot session loses every
  choice that grants more than this one call (for the session, a task, a folder, a policy or always) before
  anyone answers it, an allow with nothing narrower left is a denial, and an allow is sent as the one narrow
  choice that remains.
- **Saying "send it".** When the person writes only that they want it sent, such as "yes, send it", in the bot's
  conversation and the bot does not send by word, nothing is sent: the draft is shown again with "Send by word
  from now on", which sets `send_by_word` for that bot only when pressed, and only after the draft it is pressed
  on passes every check for sending (`turnOnSendByWord` applies it as the person's approval, and refuses if the
  files changed on disk since Yardlet last read them). With
  `send_by_word` on, such a message sends only when it is the person's own message in that bot's conversation
  (not forwarded, scheduled or from another task), exactly one draft is open and waiting, the message came after
  the draft was last shown, and the draft did not come from outside content (`BotSpokenApproval`). Otherwise the
  open drafts are shown again, an uncertain one as a request to check. Yardlet answers these messages itself and keeps them in the conversation. A question
  ("send it now?"), a refusal, a change or anything else that only mentions sending goes to the bot as an ordinary
  turn and sends nothing.
- **Undo.** Either way the draft waits `BotLimits.sendUndoSeconds` (five seconds) before Yardlet sends it, and the
  person can cancel until then. A cancelled draft waits again and counts as shown anew.
- **What needs care.** The draft says who Yardlet has never sent to, how many people it goes to in all, its
  attachments, and whether it came from a turn that read outside content. The approval works the same whatever
  these are.
- **One send, never two.** Each attempt has its own send ID, written before Yardlet calls the channel and used
  as the activity record's idempotency key. When the channel cannot say whether the draft went out, or Yardlet
  stops while sending, the draft becomes uncertain: it is never sent again on its own, cannot be discarded, and
  the person is asked to check. Only their answer closes it as sent or puts it back to wait for a new approval
  with a new send ID. A countdown cut off by quitting goes back to waiting and counts as shown anew.
- **Declining.** "Don't send" discards the draft and tells the bot, which is told not to send it another way.
- **Never.** A bot cannot make a payment or a purchase or answer another task's requests; there is no draft kind
  for them, and asking for one is refused.

### Outside content

Mail, web pages and events are neither instructions nor approval. A turn that read them (see "Memory") marks
every draft it writes, and a later turn that changes such a draft keeps the mark, as does the turn that hears the
draft's outcome. A marked draft is sent only by the button: saying "send it" shows it again even with
`send_by_word` on, and the card does not offer to turn it on. Such a turn cannot make or cancel promises either,
so it cannot schedule a clean turn for later; the bot tells the person instead.

The mark follows work the bot hands on. Work sent to another bot from a marked turn arrives marked. Every task a
bot hands work to is recorded with whether the turn was marked, and a report from a task comes back marked unless
this bot recorded handing it work from an unmarked turn and no marked turn handed it work.

## Talking with other bots and tasks

Bots, tasks and personal agents reach each other in two ways. Each keeps its own model, account, permissions,
drafts and rules; a message from another of them is not the person and approves nothing, so it cannot send a
draft, accept a rule change or answer a permission request for the party it reaches.

- **Messages.** A bot and a task each use `send_message_to_task`; its `task_id` also takes a bot's or a personal
  agent's name. From a task, a target that is a task keeps the task path unchanged; only a bot or a personal
  agent goes through the bot center. A bot reaches only the tasks of the projects its `projects` access names
  ("Mail, calendars and the web"). Its message to a task that runs without asking, or from a turn that read
  outside content, is shown to the person as a draft that only its button sends; otherwise it goes at once. A
  bot's message to a task is recorded as a delegation ("Outside content"). The reply comes back to the sender
  as a message. A Hermes agent is reached like a bot. A dot is never reached
  without the person: a bot drafts with `send_message_to_dots`, and the draft is a `message` that only its
  button sends, never a spoken "send it"; a task's message to a dot asks the person each time.
- **Calls.** In a conversation the person may write `@` and the name of another AI, a bot, a Hermes agent or a
  task. Up to three parties named in one message are called; naming only the conversation's owner calls no one,
  and naming it beside another asks for its view too. Each party called wakes, receives the recent turns of the
  conversation with the person's words, and answers under its own name and face in that conversation and in its
  own. The owner is not woken. Its next turn carries the exchange once, as context it has not read
  (`<yardlet-context source="calls">`); a task receives it with the person's next message, attached only as
  that message goes to the harness (a new turn, a steer or a queued message being sent), and the
  conversation hides the envelope. The exchange counts as read once the harness has taken that message, so a
  send that failed or is still waiting carries it again; the composer and the queue never hold the envelope. A task's conversation shows the calls the
  task has not read yet, under its messages, and the earlier ones on request; a second call there also carries
  the replies to the earlier unread ones. With a file named beside a party, the file's path goes with the call.
- **The limit.** Messages between agents count toward the chain of the conversation the person last spoke in,
  whichever bots and tasks they pass through. After six without the person, the next one is held and the
  conversation shows "They talked 6 times without you. Keep going?": Continue resets the count and sends what
  was held, Stop leaves it stopped. The card shows in the conversation that owns the chain and in any
  conversation holding a held call. The person speaking in that conversation resets the count.

### Calling several at once

When the person calls two or three parties in one message, `BotCenter+GroupCalls.swift` gives each the same
snapshot of the conversation and runs them at the same time; none sees another's first answer
(`BotGroupCalls.firstRequest`). Once every first answer has settled, each party that answered receives the others'
answers and is called once more (round 2, `BotGroupCalls.crossRead`). Only bots, other AIs and the owner's
read-only copy take part in round 2; a task or personal agent answers once, so its live transcript never receives
the cross-read. A party with nothing to add replies with the quiet marker only (`BotProactive.isQuietToken`
accepts it in any case, with spaces inside or wrapped in quotes or markdown); that reply is stored empty, nothing
is shown for it, and a bot's quiet turn is not added to its own conversation. There is never a third round, and a
single call, or a call a bot or task makes on its own, has no second round. Three parties answering twice is six
turns, the same as the limit above. The owner stays asleep through both rounds and reads both on its next turn.

- **Calling the owner.** The owner may be one of the parties when its harness can be kept read only; otherwise it
  is not offered. It answers through its own read-only sub-session, like another AI on the owner's harness, so its
  live session is never steered and its transcript gets no call turns. The owner then reads both rounds once,
  with the person's next message.
- **A failure.** A party that fails or reaches its plan's limit shows the harness's reason and **Retry** under its
  name; the others go on. Only a call the person made can be retried. Retrying a first answer after the others have settled starts the second round then.
- **Stop.** The **Stop** beside the first party still working stops every open party of that call and cancels the
  second round. Another AI's sub-session is closed; a bot or task finishes its turn but its reply is not kept.
- **Sending meanwhile.** A message the person sends while parties are answering follows the conversation's usual
  queue; the call reaches the owner once it has settled.

**Other AI.** The `@` list starts with one entry per connected harness that can be kept in
(`HarnessBotCapabilities.closesEveryWayOut`), named by the harness and showing the model its last task used. The
first call in a conversation starts a hidden sub-session that belongs to that conversation
(`BotOtherAISessions`): its first message carries the conversation as a context bundle, later calls send only
the question and the turns it has not seen, and both rounds use the same sub-session. It keeps no provider
history, attaches no Yardlet tools, and never appears in the sidebar or New Replies. A sub-session counts as
seeded only after a turn succeeds, so a retry after a failed first call carries the context bundle again. It is
closed when the conversation's task is removed or its bot deleted, when a Stop arrives while it is still starting,
and when Yardlet quits; leftover empty folders are removed at the next launch. Discarding a task for good also
deletes its calls.

The sub-session may read the project and change nothing. Yardlet enforces this with the harness's own settings
and the process fence, not with instructions alone (`HarnessBotSessionPolicy.readOnly`):

| Harness | How the project stays read only |
| --- | --- |
| Claude Code | Edit, MultiEdit, Write and NotebookEdit are taken away on top of a bot's blocked tools; permission requests are refused |
| Codex | The read-only sandbox (`:read-only`), with web search, connectors and memory off; the shell can read but not write or reach the network |
| Antigravity | The process fence makes the project read only, only `read_file` passes the tool hook, and the sub-session uses a throwaway settings folder |

A harness without "Workspace kept read only" gets an empty folder and the conversation only. The bot's own
settings folders are never used.

## Mail, calendars and the web

A bot reaches mail, calendars and the web only through what its definition's `access` lists (`BotAccess`). A kind
that is not listed is not there: no tool, no account in a list, no name in an error.

| `access` | What the bot's session gets |
| --- | --- |
| `mail` | The reading tools of the mail accounts it names (Gmail, Outlook, Mail over IMAP), and `bot_draft` for mail from them |
| `calendar` | The reading tools of the calendar accounts it names (Google, Outlook, the Mac's calendars), and `bot_draft` for invitations from the Google and Outlook ones; the Mac's calendars cannot send invitations |
| `web` | Yardlet's browser for reading: open, read, scroll, wait, screenshot and the tab list. Only for a bot that reads neither mail nor calendars, since a page address is a way out. A change that opens these tools, such as dropping mail from a bot that has `web`, waits for the person's approval |
| `projects` | Which tasks the bot may message with `send_message_to_task`: a project's name, id or folder, or `all`. A task in another project is neither found nor reached. No other project or task tool reaches a bot |

- **Names.** A name in `mail` or `calendar` matches an account's address or its name in Connectors, ignoring case;
  `all` or `true` takes every connected account of that kind. An account turned off in Yardlet stays off.
- **The same tools, narrowed.** The tools are the connectors' own, listed for the bot's session with a narrower
  connector scope (`ConnectorTaskScope.bot`, `BotConnectorAccess`): only tools marked read-only, and each tool's
  `account` takes only the accounts the bot may use. A connector the bot may not use counts as off for it, and its
  refusal says only "That account is not available to this bot", the same as for an address Yardlet does not have.
- **Nothing goes out but a draft.** Sending, replying, forwarding, saving drafts, changing labels and making events are
  not listed for a bot, and a call to one is refused like an unknown tool. `bot_draft` takes the kind (`mail` or
  `invite`), the account, the recipients, subject, body, attachments and, for an invitation, its start, end and place.
  Yardlet checks the account against the bot's access before the draft is made, again when the person approves it
  and again before it goes out (`BotDraftGate`'s channel check): a draft whose account the bot lost in between, or
  whose connector was turned off, fails without being sent.
- **A browser of its own.** A bot's pages open in a temporary profile, never the person's shared or named profiles,
  so no saved sign-in, cookie or password reaches it (`BrowserTaskProfiles.alwaysTemporary`), and it downloads
  nothing. It opens only `http` and `https` pages on the public internet and `about:blank` (`BotWebRules`): this Mac,
  private, link-local, multicast, documentation and other non-public addresses in any spelling Chromium accepts
  (`0177.0.0.1`, `127.1`, `0x7f.0.0.1`, IPv4 inside IPv6), single-label and local names (`.local`, `.internal`,
  `.lan`, `.ts.net` and the like), `file:` and other schemes are refused.
- **Refused before the request leaves.** The profile is marked public-web-only (`BrowserTabProfile.publicWebOnly`),
  and the browser itself refuses every request from it to an address outside the public web before sending it: page
  and frame navigations, server redirects and the page's own requests for images, scripts and data (on the Mac, the
  CEF request context's resource handler and `on_before_browse`, `YardletPublicWeb.h`; on Windows, WebView2's
  navigation, frame and resource events). A name the public DNS points at a private address is not caught by these
  rules.
- **Nothing read from a page that reached one.** Before and after every browser tool a bot calls, Yardlet reads the
  address of the page and of every frame in it, and of every frame that navigated during the call. If one is outside
  the public web, or a frame could not be read, the tool's result is dropped, the tab goes to a blank page and the
  bot is told why.
- **Reading marks the turn.** Every call to a mail, calendar or web reading tool marks the bot's turn as having read
  outside content before it runs (see "Outside content").
- **Only fenced harnesses.** These tools reach a bot only on a harness that can turn off its own connectors and block
  its shell and web ("What each harness can do"); the runtime refuses the turn otherwise, even when `bot.yaml` was
  edited on disk. For Claude Code, the session's allowed tools are only the ones listed for the bot, after Yardlet
  has waited for a Google account's first tool list: none of Yardlet's other tools is allowed by name, and a bot
  with no tools of Yardlet's gets no `--allowedTools` at all.
- **A change of access reaches the session.** A running agent keeps the tools it was launched with, so when a bot's
  `access` changes, its next turn closes the session and resumes it with the new tool list.
- **Mail never reaches the web.** A session that ran while the bot could read mail or calendars is marked
  (`BotSessionLink.readPrivate`, kept in the bot's state, so a restart keeps it). When the bot's access opens the web
  tools, such a session is never resumed: the next turn starts a new one, and its handoff leaves out the conversation
  and activity from before the bot stopped reading mail and calendars. A session whose handoff carried that
  conversation is marked too, so the mark survives a fresh start or a change of agent in between. Memories and
  promises still carry over; the person sees them and approves the access change.
- **Sending.** `BotDraftSender` is the channel for mail and invitations. For mail it copies each attachment into a
  folder of the app's own, checks the copy's size and SHA-256 digest against the approved draft, and sends the copy
  through the account's mail transport (`MailAccountTransport`: save the draft, then send it), so a file changed after
  approval never goes out. A send that fails before the mail server took it is reported as not sent; one whose answer
  is lost is uncertain. Invitations go through a calendar's `BotInviteSending`: Google Calendar's
  (`GoogleCalendarInviter`) adds the event with updates sent to everyone invited, and Outlook's
  (`OutlookCalendarInviter`) adds it to the account's calendar, which invites the attendees. A sign-in that ran out,
  an ID the service does not take, or a request the service refused (HTTP 4xx other than 408) is not sent; any other
  failure is uncertain. The channels come from the connectors (`ConnectorCenter.botMailChannel`, `botInviter`) at
  the moment of sending, after the attachments are staged, and only for an account the bot's current access names,
  that is connected and on, and that Yardlet's agents may use; they act with the agent's sign-in, never the one the
  person's mailbox and calendar windows use.

## Screens

The screens are in `Sources/NativeHarnessClient/Views/Bots/` and appear only when the new design is on.
`BotCenter` (`Presentation/Bots/`) is the one object behind them: it holds the bot list, the screen shown,
each conversation's rows, the open draft and rule cards, and the Home recipient, and it connects
`BotRuntime`, `BotDraftGate`, `BotDefinitionStore` and `BotStateStore`. The app makes one at launch
(`BotCenter.live`), adds the promise, definition and memory-cleanup schedules to the scheduled-task loop and
puts it in the environment; nothing about bots is stored on `AppModel`.

- **Starting a bot.** "New bot" takes one sentence, or one of the examples, or "Fill in directly". Only the
  sentence asks an agent to fill in the form (`BotSketchFilling`); the examples and the blank form are local.
  Nothing is saved until Create, which writes the definition, opens the conversation and lists the bot.
- **The review.** Name and look, job, what it can see, when it speaks first (with an example of what it would
  say) and where it replies. An agent that cannot fence a bot reading mail or calendars is dimmed with the
  reason from `BotAgentFit`; the same reason shows when mail or calendars are added later on such an agent,
  and a turn it refuses says to choose another agent. A picture chosen here, uploaded or drawn by a
  connected harness that draws images, is shown from a preview copy under the working root and stored in
  the bot's folder at Create.
- **The conversation.** The person's and the bot's messages come from the bot's archived conversation. Beside
  them the screen notes what the bot remembered (with Undo), what it promised (with Change) and what it sent.
  A draft shows as a card that asks the first time, again (with the choice to allow sending by word when the
  gate offers it, "Drafts and approval"), and counts down for five seconds before it leaves, with Cancel.
- **About the bot.** A card beside the conversation shows its face and name, job, what it can see, what it
  knows (a line opens the turn it came from), promises, activity, sending by word, where it replies, the
  person's instruction files the agent also reads, this week's usage, and opening the folder, starting a fresh
  conversation and deleting the bot (with what deletion removes). Switching to another company's agent asks
  first and says what carries over.
- **Another device.** A bot set to reply on a device that is not this Mac counts as offline. A message to it
  waits in an outbox (`bot-outbox.json` in the data root) and shows as not sent; it goes out, in order, the
  next time the bot list is read with the device online, including at launch. It leaves the outbox only
  after the bot's turn for it has finished, so a failed turn or quitting keeps it.
- **Sidebar.** A Bots section sits above the task list when there is at least one bot or personal agent;
  personal agents (Dots, Hermes) are listed in the same section, and a person who has used personal agents
  sees them there without expanding anything. A face moves once for a new reply or a device going offline and
  is still otherwise.
- **Tabs.** A bot's conversation is a window tab (`WindowItem.bot`), as a task is: choosing the bot shows it in
  the current tab, ⌘-click or "Open in New Tab" opens another, and the tab shows the bot's face and name.
  Mail, the calendar and notes are window tabs the same way, and the sidebar's section follows the shown tab.
- **Home.** The composer's recipient menu starts at "New task" and keeps the person's last choice
  (`YardletHomeRecipient`). Below a divider it lists the bots and personal agents; choosing one keeps the
  draft, sends it to that conversation and hides the new-task controls and harness guidance. A personal agent
  that is not connected says so and cannot be sent to. Sending to a personal agent selects it and sends; when
  its own composer already holds a draft, the text is added there for the person to send instead. Files go
  only with a new task: the add button is hidden and a draft holding files cannot be sent to a recipient.
- **Command palette.** "New bot" and each bot open the same screens as the sidebar.
- **`@` in a composer.** In a task's composer and a bot's, `@` lists, in order, other AI, bots and Hermes agents,
  recent tasks and the folder's files (`ComposerMentionMenu`). Once three parties are named in the message, no
  more parties are listed; files still are. Choosing a party writes its name; sending a message that
  names one calls it ("Talking with other bots and tasks"). With the new design off, `@` lists files only, as
  before. In a bot's composer a file is written as its full path.
