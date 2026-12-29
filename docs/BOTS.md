# Bots

A bot is a personal agent the person defines and keeps using in one long conversation. This document
covers the engine that stores a bot's definition and state, in `Sources/NativeHarnessClient/Bots/`. No
screen or harness run uses it yet; it is engine code that builds on macOS, Windows and Linux.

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
| `schedules`, `events` | `[]` | Each item needs `when`; `enabled` defaults to `true` |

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
- Anything else applies at once: narrowing access, turning off or removing schedules and events, and
  editing the name, look, instructions, `speaks_first` or `memory_cleanup`.
- Who changed the file does not matter. An edit through the app, a proposal in conversation and an agent
  writing the file directly all go through the same check.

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
| Promises | What the bot said it would do and when, its scheduled task, failures in a row (three pause it) and the last outcome |
| Activity | What the app saw the bot's tools do, with an optional idempotency key that records an action once |
| Session links | The harness, account and session a bot's task runs in, and which definition and memory revisions it last received |

A forgotten memory stays as a tombstone: the same text, compared without case or punctuation, is refused
until the person says it again and asks to keep it.

Every bot row carries a workspace ID, so memories can later be split by workspace without a new schema.
The limits the bot features share are in `BotLimits`.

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
