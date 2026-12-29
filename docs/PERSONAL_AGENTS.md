# Personal agents

Personal agents are the person's existing cloud agents, listed in the sidebar's **Personal agents** section
under Home and Scheduled tasks, apart from the projects and chats. The heading folds the section; a window
opens it at first only when this Mac has read the account's agents before, and keeps the choice after that
(`Yardlet.sidebar.personalAgentsShown`). Each row shows the agent's picture, name, **Offline**, **Paused** or **Working**
and its unread mark; a folded heading carries the mark for them all. While the list cannot be read the section
says why, with **Open Accounts** for a missing sign-in or runtime and **Try again** or **Reconnect** otherwise.

Choosing an agent opens its conversation in the window's tab bar as choosing a task does: in the current tab,
in a new tab with Command-click or **Open in New Tab**, and beside the shown task with **Open in Split View**.
An agent tab has the agent's picture and name, keeps its place among tasks for tab shortcuts, history, pinning
and reopening, and is saved in `splits.json` as `{"kind": "personalAgent", "agent": {...}}`. A split view holds
at most one agent pane beside its tasks, saved as the pane's `agent`; opening another agent into it takes that
pane. An earlier Yardlet reads an agent tab as Home and an agent pane as an empty pane. A tab whose agent is not in
the chosen account says so and offers **Open Accounts**.

The first provider is ChatGPT dots. With several Codex accounts the section's heading
has a menu of the account the dots are read from; a window starts on the account the
app's watch follows (below). Its runtime-owned ChatGPT login is used for Dots;
Yardlet does not create a dot or a coding session to represent it. An agent's
account, user, profile, messaging room and root coding thread are separate identities.

## Providers

The section lists the agents of every registered provider together, in the order the providers are registered.
Each provider is a `PersonalAgentClient` registered as a `PersonalAgentProvider` under its own
`PersonalAgentProviderID`; `PersonalAgentRouter` reads every provider's list at once and sends each later call
(messages, sending, uploads, details, the room observation) to the provider named in the agent's identity
(`PersonalAgentIdentity.provider`). A provider's list must hold only its own agents, or the router takes it as an
answer it cannot read. Dots and Hermes Agent are registered today (`AppModel.personalAgentProviders`); Hermes
only when the Hermes CLI selected in Settings offers `hermes gateway attach`, checked once per CLI binary
(below, "Hermes Agent").

What a provider supports is on each agent as `PersonalAgentProviderCapabilities`: attachments, replies, input
requests, Activity, spawned threads, schedules, computers, pets, opening the original app, memory files and
stopping a turn. The details panel, the composer and the header show only what the agent's provider supports, and
the router answers an unsupported read with nothing instead of asking the provider. Dots supports everything but
memory files and stopping a turn; Hermes supports input requests, schedules, memory files and stopping a turn.

When one provider cannot be read and another can, the section keeps the readable provider's agents, keeps the
agents last shown for the other provider marked **Offline**, and shows no section-wide failure
(`PersonalAgentCenter.providerFailures`). A sign-in that ended or changed at one provider removes only that
provider's agents and kept readings, whether the list read or a later read of that provider's agent found it, and
the app's watch for new messages stops following only that provider. When every provider fails, the section shows
the first provider's failure, keeps the agents of providers that could not be reached as **Offline**, and removes
those whose sign-in ended. This holds also when the last provider still reachable fails later, while the section
is open: the section shows a failure with **Try again** rather than saying the account has no agents. A
conversation or split pane shows its own provider's failure before the section's, so two providers failing for
different reasons each show their own.

Dots keeps every saved form it had: its identities are written without a provider, and anything written
without one is read as Dots, so `splits.json`, drafts, kept readings, notification identifiers and the agent tools'
references are unchanged for Dots. Another provider's identity is written with its provider, and every key derived
from it carries the provider too (`PersonalAgentProviderID.scoped`, `PersonalAgentIdentity.roomKey` and
`reference`), so two providers that use the same account, agent or room IDs never share a draft, a kept reading,
an unread mark or a notification.

## Hermes Agent

Hermes Agent's profiles are personal agents through Hermes's own shared gateway (`hermes-gateway-v1`), the
protocol its desktop app and terminal UI use; coding tasks keep using `hermes acp`, and new coding tasks do not
offer Hermes. Yardlet runs the selected Hermes CLI's `hermes [-p <profile>] gateway attach --json`, with `--start`
on the first attach and `--recover` on a reconnect, at most three recoveries a minute per profile. The reply's
WebSocket address must be `/api/ws` on the loopback address over `ws`, or any host over `wss`; anything else is not
dialed. Yardlet dials it with the reply's two subprotocols and no `Origin` header, checks that the gateway chose
`hermes-gateway-v1`, waits for `gateway.ready`, and declares itself with `client.capabilities`
(`server_requests: true`, `client: {name: "yardlet", version}`). The single-use ticket is used once and never
logged, stored, put in a URL or shown in an error. A Hermes without `gateway attach` adds nothing to the section;
one whose gateway cannot be reached reads as that provider's failure, its agents **Offline**, and Dots stays as it
was. Hermes needs no Codex account: without one, or without a Codex CLI, the section lists the Hermes agents alone
and the app's watch for new messages follows them under the account choice `hermes`. The watch treats an
unreachable gateway as a pause and tries again rather than stopping. A dropped connection reconnects with a growing pause (1 to 30 seconds), resumes the same session and shows
**Reconnecting** meanwhile; closing the section or the app closes every connection.

`profiles.list` names the agents. Only named profiles, folders directly under `~/.hermes/profiles/` (or the root
`HERMES_HOME` names), are personal agents; the default profile is not, because Yardlet's Hermes coding tasks use
it and Hermes asks that two agent processes never share one profile's memory. A profile shares the root
`auth.json` sign-in as Hermes arranges. A row whose folder resolves elsewhere is left out. The agent's name is the
profile's display name, else its name; its identity is the machine's `install_id` with the profile name, under the
`hermes` provider.

Each profile is one room. Its conversation is the profile's **Bot Chat** session (`canonical_session`), else its
newest one; a profile without either starts one at the first message with `session.create` (source `gui` when the
gateway lists it, else `tui`, and the `client` label when accepted). Every window and the watch for new messages take
that session over as soon as it exists, so a second window does not start another one. Opening the room attaches with
`session.resume`, which also restores a turn still running (`inflight`) and the questions still open (`prompts`,
`open_requests`); later reads come from what the connection keeps and `session.history` after each turn. **Refresh
conversation**, returning to the room and bringing its window forward ask `session.history` as well, unless a turn runs. Streamed text shows as the agent's bubble while it
arrives and stays, also through a lost connection or a history that could not be read, until the history has a newer
reply. A message whose delivery is unknown counts as sent once a newer row of the history has its words. A message is `prompt.submit` with the draft's request ID as
`submission_id`, so a retry is never admitted twice; while a turn runs it is `session.steer` into that turn, and
the composer's Stop button sends `session.interrupt` (`prompt.cancel` when no generation is known). Files and
replies are not offered. The app's watch for new messages holds one connection per profile and reads a room after
each finished turn or new question.

Approvals and clarify questions use the same request cards as Dots. An approval offers Allow, Deny and Cancel and
answers `approval.respond` with `once` or `deny`; **Always allow** and **Allow this conversation** are never
offered and an answer that asks for one is refused before it is sent. A clarify question is a form with its choices
and answers `clarify.respond`. Approvals and clarify questions Hermes sends as server requests (one to five
questions, `{answers}` keyed by question, `{}` to cancel) are answered on that request; a request for another session,
with several answers per question, from a plugin command, for a password, a secret or anything else Yardlet does not
show is refused at once (`-32601`), so the agent does not wait for it. An answer the connection could not send
keeps the card open and says so.

**Scheduled** lists the room's session heartbeat (`session.control.read`, when Hermes offers it) above the profile's
cron jobs (`cron.manage` `list`), disabled ones marked **Off**. The two are kept apart because they run differently: a
heartbeat (`/heartbeat`) re-enters this conversation only while it is idle and merges missed ticks into one, so its row
says so and shows its interval or **Paused**; a cron job runs in its own session, so its row shows its schedule and,
when Hermes recorded one, the provider and model it was pinned to when it was made. A job whose last run stopped at
Hermes's preflight check (`last_status` `blocked_config`, which spends no tokens) shows **Setup needed** with Hermes's
reason. A Hermes that cannot read the heartbeat lists the jobs alone. The adapter also
reads, admits and cancels one cron firing (`cron.status`, `cron.submit`, `cron.cancel`); the details panel only
lists jobs and changes none.

**Memory** in the details panel shows the profile's `SOUL.md`, `memories/USER.md` and `memories/MEMORY.md`. Each
opens in an editor with **Revert**, which reads that file again and drops its edit, and **Save**; edits belong to
the agent they were typed for and are dropped when another agent opens. A file that cannot be read shows why in its
own row, with **Try again**, and leaves the other files editable; `USER.md` and
`MEMORY.md` show their size against Hermes's limits (1,375 and 2,200 characters) and say when an edit goes over.
Only these three names in the profile's own folder are read or written: a profile name outside Hermes's naming,
a folder or file that is a symbolic link or not a plain file, a file over 256 KB or not UTF-8 text, or a path that
leads out of the profile is refused, and a file that changed since the edit began is not overwritten, also when it was
read again or saved from another window meanwhile: the editor says so and keeps the typed text. Every folder on
the way is opened without following links; a write goes to a new private file in the same folder, checks that the
original is still the file it read, and renames over it. A file Yardlet creates is readable only by the person. Only the person's Save writes
them; nothing the agent says reaches this path. Hermes reads memory at the start of a session, so a saved change
applies to the next one.

## Reading

The native conversation reads as a messenger. The person's words sit at the right in
an accent bubble with the accent's readable text color; the agent's sit at the left in
a bubble of the elevated surface with a hairline edge, each bubble as wide as its words
up to 520 points. The first message of an author's run carries the author's picture
and name; the ones after it follow closely without them. Beside each bubble's bottom
its sent time shows on hover or keyboard focus (the time alone for today's, the date
too for an earlier day), and under it the actions: **Copy message** and **Reply**
where the room takes replies. A divider names each new day
(**Today**, **Yesterday** or the date). Missing times stay absent. Files and links show
as chips, and failures above the history or the composer as notices with their action.
In the
sidebar row, the conversation's header and the dot's details, the picture is the
dot's pet moving as it does in the provider's app: the pet its profile names, read
from the account's pets, plays its idle motion, and its working motion while the
dot is at work (see "What the dot is doing" below). Beside each message and with
Reduce Motion on, the same pet holds the idle motion's first frame. Until the pet's sheet is
read, or without one, the picture is the still snapshot the profile names. Only a
sheet of the provider's known sizes is shown, and only its two rows the dot uses
are kept. The pet plays only while its window is on screen and uncovered, not
scrolled out of its list, and Yardlet is the active app; otherwise its layer
animation stops on a still frame. A pet that is gone, a sheet
that cannot be read and a sheet of another size leave the still snapshot; the next
connection reads the pet and its sheet again.

Pictures and sheets are read without the account credential from the provider's
signed storage and bounded in size. Their bytes are kept by version with the dots'
reading (see "Kept readings" below), so a picture or sheet of the same version is
not read again; until a picture arrives, or if it cannot be read, the dot's initial
stands in.

The conversation opens on the latest page of the room. Reaching its top reads the
next earlier page once, keeping the message you were reading in place; a failure
waits for **Try again**, and **Load earlier messages** reads another page by hand.
Yardlet does not download the whole history in advance, and reading sends no read
receipt. Pictures (PNG, JPEG, GIF and WebP, told by the type the provider declared,
or by the file name only when it declared none) show in place: the person's as small
squares above their words, as a coding conversation shows sent images; the dot's whole,
at most 320 points tall (240 when there are several) and 400 points wide, or as a
square when the provider recorded no size. Each picture's space is set before it
arrives, so the place being read does not move. A picture is read only when its row
comes near the view, at most two at a time, and a row that leaves before its turn
reads nothing; it is read as an attachment is, refused unless storage answers with a
picture, decoded off the main thread at a bounded size and kept in memory only for the
account, never on disk. One that cannot be read shows **Try again** in its place;
the rest of the conversation is unaffected. A file still being made shows a waiting
placeholder until a later read. Choosing a picture opens it in the native preview, as
other file attachments do, with an explicit save action.
A link the dot attached opens in the browser when chosen; other attachment types are
named but cannot be opened here yet. Reacting,
pausing an agent and changing its settings are not implemented. Files and photos
are added from the composer, replies are read and sent in a dialog over it, and
approvals, forms and option questions are answered where the message asks them
(all below).

## Opening the dot where the provider shows it

The conversation's header, the window's title row or a split pane's header, shows the
agent's picture, name and what it is doing, **Open in Dots**, **Refresh** and the
details button. Its generic words name a personal agent rather than the provider;
only the external menu names Dots. **Open in Dots** offers **Open This Dot on the Web**,
the dot's own page on the provider's website, and, where the provider's app is
installed, **Open Dots Home in ChatGPT**. The app takes only its Dots home, not a
particular dot, so the two are named for where they go. A message or attachment
Yardlet does not show yet has a link under it to the dot's page. Nothing is opened
until the person chooses it. The page opens as any web link in a conversation
does, in the Mac's default browser; the app is found by its identifier, wherever
it is installed. Either uses the sign-in its browser or app already has: no
credential is transferred and no destination account is switched. The app's current
account may be another than the one chosen in Yardlet. Opening confirms only that the address was
handed on; a failure says so under the conversation.

## Dot details

The details button in the conversation's header shows the dot's details; they start
hidden and the choice holds for the window while it moves between agents. Beside the
conversation, where the window has room, the details show its
picture, name, account and whether it is paused; its **Activity**; its **Codex
tasks** (below); its **Scheduled** tasks; the **Computers** its root thread can use; and its **Outputs**
(below). In a narrower window
the conversation keeps its width and the details button raises them
over it, below the header, as a floating card the way a task's rail is raised; their
close button, the same header button, a click outside or Escape hides them again. Each
part is a card in the look of a task's rail cards. Each part loads and fails on its own, so a part that cannot be read never
holds up the conversation; a changed account clears them all.

These parts only read. Activity is the dot's own task list, empty until it has
tasks; it is not the list of its execution threads.

**Codex tasks** lists the tasks the dot's conversations started, newest first, five
with **Show more**. They are the threads its profile binds (`GET /tbo/{dot}/threads`)
whose binding names one of the dot's conversation roots as parent; the history host's
own metadata names no parent for them, so only that listing ties them to the dot. The
list is read when the details first show, with each thread's metadata from the
execution-history host, and the section is left out while it loads and when there
are none. A row's second line says where the task ran: **Cloud computer**, or the
computer's name from the dot's computers with the last part of its folder, never the
whole path; **Another computer** when its computer is not among them. Yardlet does
not tell whether that computer is this Mac. The agent loop of these tasks runs on the
provider's side, also when their commands ran on a person's computer, so their
history is only on the execution-history host: no local Codex session exists for
them and Yardlet links them to none. Choosing one opens it as an Activity task opens
(below). A computer being attached
means the dot may use it; it is shown as connected or offline only when the
provider says so. Nothing here starts work, connects a computer, runs a schedule or
changes the dot.

## Outputs

**Outputs** lists what the dot produced, newest first, three at a time with **Show
more**: the files and links the dot sent in its conversation, and what its tasks
presented as results. A task's results are the files its completed answers cite as
output (`:codex-file-citation`, a file or a web address, not those cited as a source) or
link as files, the
pictures it saved, and the pages a connector says it created or updated
(`openai/resourceActivities`). Files a person uploaded, pages only read, files only
edited, and anything inside code or raw HTML are not outputs. An output without a time
from the provider is listed after the dated ones and is not given one.

The tasks read are the dot's own: its current root, once the dot's profile names that
root (`GET /tbo/by-thread/{root}`), the threads its profile binds
(`GET /tbo/{dot}/threads`), and threads they spawned whose metadata names them as
parent. This list is apart from Activity's and does not widen it; no account-wide
thread list or file library is read. When the list is first shown, the first page of
each task's turns is read with every item of those turns, from the execution-history
host, as an Activity task is read; messages come from the conversation's own pages as
they are read. **Look further back** reads the next pages of the tasks' work and an
earlier page of messages from the list's own cursor, without moving the conversation.
The list is read a part at a time; **Look further back** is available while more pages
remain. A part that could not be read says so, keeps what was found and is read again
by **Try again**. A deleted message's outputs
are removed and do not come back from an older read.

Choosing an output opens it from where it came from. A file of the conversation opens
as an attachment does. A link opens in the browser; an address on the dot's computer,
such as localhost, is not opened on this Mac. A file on the dot's computer is read
from that computer, never from the same path on this Mac: its thread's metadata names
the computer (a thread that names none uses its verified parent's), and Yardlet
connects to the provider's execution host under its own name (`yardlet`), declaring
no app verification, then asks for the file's metadata and bytes
(`fs/getMetadata`, `fs/readFile`) and closes the connection. The file opens in the
same native preview, with **Save…**. A file larger than 64 MiB is refused whole,
never cut short. If the host asks to verify the app, or sends any other request, the
read stops and says so; Yardlet answers none and does not try again another way. Why
an output did not open is shown directly below its file, with **Try again**, also
while an Activity task covers the conversation. If newer outputs move that file
past **Show more**, the list includes it so its retry remains beside the file. A reading that another dot, account or
connection replaced shows nothing when it ends.

Synthetic responses cover collecting outputs, opening files and handling failures.
A read-only check against the provider also read an existing dot's output list and
reached the remote file's metadata using Yardlet's own client identity. The file's
contents could not be read: `fs/readFile` returned an internal error (`-32603`).
Remote file opening is therefore not yet verified against the provider, and the
dot's web page remains an alternative. This check does not establish whether other
accounts or environments accept the connection.

Any page, a site or pull request among them, that the dot attached or linked, that a
connector says it created or updated, or that a task's answer cites as output at a web
address, is listed as a link and opens in the browser. Not listed yet: a web address
a task's answer only links in its text (the provider's app picks pull requests and one
local site from there), a live document session, a citation of a provider Page by its
ID alone, and the results of sites and other connectors that do not report
`openai/resourceActivities`. Pages and sites have no viewer or editor here.

## Reading an Activity task

Choosing a task in **Activity** shows its execution record in place of the
conversation, in the same conversation view as a coding task, with no composer.
A Codex task from the details opens the same way. It only reads: it does not
resume, stop, answer or start the task. Back returns
to the conversation where it was left: its scroll position, draft, attached files
and any answer being given stay, because the conversation stays under the task,
still and taking no input; uploads already under way carry on. A task opens only from the Activity, or the bound
threads, that the transport itself read for that dot and account; no other thread is
read. The two lists stay apart: a bound thread is read through the same scope as the
Outputs' threads and does not widen the Activity's.

The record arrives in two kinds of pages. The task's metadata never stands for its
turns. Opening reads the newest five turns, then the first hundred items of each,
one turn at a time. Earlier turns are read when the person scrolls to the top or
chooses **Load more history**; more of a turn's items when its work is shown and
the person chooses **Load more items**. A record is complete only when both the
earlier turns and every turn's items have run out. A page too large to carry is
asked for again from the same place with half as many items, down to one; past
that the turn says it is too large.

Failures stay where they happened. A task the provider no longer has says so and
is not shown as empty; a task with no turns says it has none. If some turns' items
cannot be read, the others show and a line above the record offers **Try again**;
an earlier page that fails keeps the turns read and its way back to them. A page
that repeats or omits its cursor, or names another thread or turn, is refused
rather than taken for the end. Items Yardlet cannot draw are named, not hidden.
The task ran on the provider's computer: its web links open, but paths and file
links name that computer's files and are never opened, shown in Finder or read
on this Mac.

The record is read when the task opens and when the person refreshes it; a task
that is still running does not update by itself. Its subagent threads are not
followed.

While the sidebar section is open or a tab or pane holds an agent, a native WebSocket subscription
invalidates the displayed conversation when its room changes. Reconnection reads
the displayed range again, including edits, deletions and any missing pages. Returning to an already-selected
agent's tab or pane, uncovering its window or bringing its window forward also refreshes the conversation
after a short cooldown, leaving an open Activity task record as it is and never retrying an ended or changed
sign-in. Folding the section with no agent tab or pane left, or closing the window, stops the window's connection;
existing cloud work continues independently. The app's own watch for new messages
(below) is separate and keeps running.

## New messages while you are elsewhere

While Yardlet runs, it watches the dots of the account a window last read them
from, so a reply is noticed in Tasks or with every window closed. The account is
remembered once its dots have been read and forgotten when it has none. Yardlet keeps
one reader of its own for that account, apart from any window's, on the same
messaging topic. When the topic says a room changed, only that room's newest page is
read. A message from the dot that is newer than any read before counts as new; the
person's own messages, edits and older messages coming into the page do not. When
the watch starts, and after it reconnects, each room's newest page is read once.

A dot with something new is marked on its sidebar row and, while the section is folded,
on the **Personal agents** heading, orange when the message asks for input or an answer to an option question.
Opening the dot's conversation clears the mark and withdraws its notifications. The
mark is Yardlet's own and kept in memory only; nothing is marked read at the provider.

Each new message is also a system notification through the same permission as task
notifications: the dot's name and its words on one line, cut short. A request gets a
notification of its own. Messages that arrive close together are gathered for two
seconds into one notification per dot, which a later one replaces. A dot whose
conversation is shown in a window while Yardlet is the active app is neither marked
nor announced. Clicking a notification brings Yardlet forward and opens that dot's tab in the window,
or focuses its pane in a split, under the account it came from.

A dropped connection, sleep and a lost network reconnect after a wait that doubles up
to 30 seconds, as the window's subscription does; when the dots cannot be read to
begin with, the read is tried again after a wait that doubles up to a minute. A
changed or ended login, or a runtime that cannot start, stops the watch and clears its
marks; it starts again only when a window reads that account's dots. Settings ›
Notifications › **Personal agent
messages** turns it off (it is on by default): the reader stops, the marks go and the
remembered account is forgotten.

## Kept readings

What a window last read of an account's dots is shown at once by the next window
and, after a launch, before the provider answers: the dot list, each dot's newest
messages as shown (one page, at most 20), and the bytes of the profile pictures and
pet sheets. Nothing kept counts as read now: the window reads the provider as
before, and its answer replaces what was shown, edits and deletions included, so a
message deleted at the provider goes and does not come back. The same page read
again draws nothing again. Selection, drafts, reading position, details, Activity,
Outputs, replies and the room's observation stay with each window and are not kept. On Windows a dot opens where the
window left it, and at its end when it was left there or a message or question came meanwhile.

The dots' list is read beside the account's primary selection, and a room's newest
page beside the room, each still checked against the login it began under.

Between launches the readings live in `~/Library/Caches/Yardlet/personal-agents/`,
one folder per provider, account and user named by a digest, never by an ID (a Dots folder's digest has no
provider in it, as before); folders are
private to the user (0700) and files too (0600), written whole off the main thread.
A folder holds only the dots of its latest list: a room or picture the list no
longer names is deleted. They are kept per account choice and home, and shown only
for the account and user they were read under; another account read through the
same choice replaces them. No credential, signed location, draft or input-request
answer is written.

They are deleted, so nothing stays behind:

- when Settings › Notifications › **Personal agent messages** is off: turning it off
  deletes the folder, and nothing is written while it stays off (the windows of one
  run still share what they read in memory);
- when a read finds the account's login ended or changed (signed out, or signed in
  as someone else): that account's folder;
- when the account is removed from Yardlet's accounts, by **Remove from List** or **Sign Out
  and Delete**: that account's folder.

Deleting the folder by hand is always safe; it costs only the instant first view.
No credentials, messages, provider history or browser profile are copied into the
Yardlet session index.

## Agents reading the dots

Three of Yardlet's session tools let an agent in any task read the person's dots:
`list_personal_agents` (each dot with its reference, name, pause, unread mark,
first page of Activity and its bound threads with kind, times, status and where they
ran), `read_personal_agent` (the conversation, newest page first, with an opaque
cursor for earlier pages) and `read_personal_agent_thread` (one Activity task or
bound thread as compact text of its turns, five turns a page with each turn's first
hundred items, and a cursor for earlier turns). They read through the app's watch
(above): the same reader, login and runtime, and no other credential path. While the
watch is not running, the setting is off or the login ended, they answer that the
person should open Personal agents. They only read: nothing is sent, answered,
uploaded or marked read, the unread marks stay, and no turn starts. A thread is read
only after the transport itself listed it for that dot and account, in its Activity
or its bound threads; any other thread is refused before anything is asked.
In a task that asks the person, its first read of the three asks once on Yardlet's
card ("Allow this task to read your personal agents?"); its later reads go without
one (docs/AGENT_BROWSER_TOOLS.md, "Approvals").

## What the dot is doing

While a window shows an agent's conversation, on screen and not covered, minimized or
hidden (another app being in front does not count), Yardlet observes the selected
dot's room as the provider's app does: it subscribes to the room's live topic on the
same WebSocket, and once that subscription is answered, registers an observer with
a request that carries no body. Only states bound to that registration are shown,
in increasing revision order. A malformed state, or one for another room, ends the
observation until the window asks again; a dropped connection, a temporary
unavailability, a timeout or a server error registers again after a wait that
doubles up to 30 seconds. Covering the window, choosing another dot, another
account and leaving the agent's tab or pane end the observation, leave the topic and clear
what was shown. Reading and sending messages do not depend on it.

The pet plays its working motion only while the room's attached thread is working,
searching, creating, paying or thinking. Waiting for input, a failure, a finished
turn, a pause and no state at all show the idle motion; a message being sent or a
conversation being read is never taken for work. While the room's turn is active,
the conversation's header shows the provider's words for it; a paused dot shows
Paused. Yardlet reads no runtime from the dot's host, so it knows only what the
room says: a question the host is waiting on shows only if the room names it, and a
thread run on a local computer is judged by its room like any other. A dot's pause
is its profile as last read; once its room shows a turn under way, that pause no
longer stands until the profiles are read again. A changed login found by the
observer clears the view, as any read's does.

## Sending and drafts

Return or the send button sends the text the person wrote. The editor uses the
same input-method handling as the task composer. A confirmed send is displayed
separately until the conversation query includes it, so it cannot hide missing
history or move earlier messages out of order.

Drafts, their file copies and pending request identities are saved under
`~/.yardlet/personal-agent-drafts/`, or `%LOCALAPPDATA%\Yardlet\personal-agent-drafts\`
on Windows, separately from coding tasks. The key binds
the account home, account, user, dot and room. Changing the executable for the
same account home retains the draft. Files are private to the current OS user.
Unreadable draft files are preserved, and a failed save prevents a new send.

An uncertain delivery keeps the original text and request identity. Refreshing
can confirm it; an explicit retry uses the same provider idempotency token.
Restarting or switching accounts never retries a send automatically. If the
service requires additional verification, the attempt stops and the draft stays.

If delivery cannot be resolved, **Edit message** asks the person to acknowledge
that the earlier message may already have arrived, then returns the retained text
to the editor. This action sends nothing. An unreadable draft can be replaced
only after **Start a new draft** preserves its original bytes in a private backup
beside the draft file. Those backups remain until the person removes them.

Background changes to the coding-task index do not move an agent's tab or pane. Explicit
task navigation from a notification, the menu bar, the resource window or an import
sheet shows the task as it would from any tab. Back and forward move through a tab's
history, agents and tasks alike.

A coding task counts as seen only while a window shows it. An agent tab shows no coding
task, so while every window shows an agent or is closed, the selected task's completion,
failure or approval request marks it unread and posts its notification as for any task
in the background.

## Files and photos

The **+** button, a paste or a drop on the composer adds files and photos to the
dot's draft, up to 8 in a message and each of 1 byte to 20 MiB, as the provider's
composer allows. A room the provider marks as only shared with the person, or
waiting on a message request, takes no files; the button and drops are off there.
Each file is copied into the draft's folder when it is added, and only that copy
is read afterwards: the original is never moved, changed or deleted. A photo shows
as a thumbnail and any other file by its name, with a spinner while it uploads and
a mark when it did not. **Retry upload** tries the failed files again; removing a
file stops its upload in Yardlet and deletes the copy, and nothing is deleted on
the provider.

Each file goes to the dot's room as one ordinary upload, and the message names the
returned file IDs. Before upload, photos are prepared as the provider's composer
prepares them: HEIC, HEIF, MPO and AVIF become JPEG under the same name, and a
picture larger than 2048 pixels on a side or 1 MiB is redrawn at most 2048 pixels
on its long side. The redrawn picture is upright and leaves out the original's
metadata and any later frames; a type this Mac cannot write is sent as it is.

A message may be files alone. Pressing Send while files upload sends the text and
files as they were at that moment once the uploads finish; the editor waits
meanwhile. A file that did not upload stops the send and is never left out
silently. A message whose delivery is uncertain keeps its words, file IDs and
request identity, so a retry sends exactly the same message and uploads nothing
again. Files picked for one dot or account never join another's draft, and a
changed account stops the uploads in progress.

The draft remembers each file's copy and, once uploaded, its file ID. After a
restart, files that had not finished uploading come back marked as not uploaded
and wait for **Retry upload**; nothing uploads by itself. A file whose copy was
made while the draft could not be saved is kept and comes back the same way. A
draft without files is saved in the same format as before. The copies are deleted
when the message that carried them is confirmed or the file is removed.

Uploading and sending files act on the provider account. Their behavior here was
checked with synthetic responses, not against the provider.

## Replies

A message of the room offers **Reply** in its context menu. A reply in the room
shows a line of the message it answers above it, unless the message before it is
of the same thread; a message with replies shows **View replies** under it, or
their number when it can be counted. Choosing any of these opens the **Replies**
dialog over the conversation, anchored on the composer, as the provider's app shows
it: the thread's first message, when it is known, then its replies. A thread is the
chain back to its first message, so a reply to a reply answers that reply while it
belongs to the same thread. The dialog reads the thread's own pages
(`GET …/messages?reply_root_message_id=…`), the latest first and earlier ones as its
top comes into view, apart from the room's; a thread whose page names no earlier
cursor has no earlier replies, and a repeated cursor ends it too. A failed page waits
for **Try again**. While the room's subscription reports a change, the open thread
is read again from its latest page back to the earliest reply read before, so a change
to any reply shown is seen; a failure keeps what is shown and offers **Try again**.
Nothing polls, and what a page leaves out is never taken as deleted. The room, the
thread and a message's card all show the same read of a message, and a reply whose
delivery was uncertain counts as arrived once any read shows it under its request.

A count is a number only while the room's loaded history reaches from that message
to the latest one and no reply to it is waiting to be sent or confirmed; otherwise
**View replies** says nothing about how many there are. A message deleted since it
was quoted shows as deleted, even where the reply embedded its earlier words. When
two reads of a message disagree, a deletion stands, then the provider's later change,
then the read that started later.

The dialog's composer is the conversation's own, with the same draft, files and
upload state; opening, closing or switching threads moves nothing between drafts,
and the room behind keeps its place. Its close button, a click outside it and Escape
close it; an Escape an input method takes while composing does not. Closed by its
button or Escape, it gives focus back where it was; a click outside leaves focus with
what the click chose. Opening it puts the caret after the draft rather than selecting
it. A long thread draws only the replies in view and reads its earlier replies when its
top comes into view, keeping the reply being read in place, also when that reply
becomes shorter than where the view started in it; a new reply moves it to
its end only while the person reads there, and otherwise offers **New replies**. Send from the dialog fixes the message it replies to at that
moment: closing the dialog or opening another thread while files finish uploading
does not change it, and an uncertain reply is retried only by the person, with the
same words, files, target and request identity. Such a pending reply is saved in a
draft format earlier versions cannot read: they send nothing from it and keep the
editor locked until the person chooses **Start a new draft**, which keeps the saved
draft as a backup, so it is never sent as an ordinary message. A reply carries only
`reply_to.message_id`.
A room only shared with the person, or waiting on a message request, takes no reply,
as it takes no file; its threads can still be read.

Replying acts on the provider account. It was checked with synthetic responses, not
against the provider.

## Requests and questions

A dot's message can carry an input request (`content.elicitation`). Yardlet keeps it
as the provider sent it and shows a card in that message, in the same form as a coding
task's request card. A request is answered only through its card; an ordinary reply in
the conversation never stands in for it. The request is classified in the provider's
own order of checks:

- **Approvals.** An empty form that says what it asks (a nonblank message) is a plain
  approval: Allow, Deny (sent as `decline`) and Cancel. A connector's tool call
  (`codex_approval_kind` `mcp_tool_call`, with an empty form and the metadata the
  provider's schema requires) shows the tool, its parameters as the provider lists
  them and the full parameters on request. Denying it sends `cancel` with
  `_meta.codex_approval_cancellation_reason` `user`, as the provider's own client does.
  **Always allow** and **Allow this conversation** appear only for the scopes
  (`persist`) the request offers, and never for a sensitive write (below). A browser approval with an origin and offered scopes
  is shown the same way.
- **One database change.** A sites database delete, insert or update is allowed only
  when its confirmation summary is the provider's canonical form of a valid change
  bound to its row, at most 500 characters. It is allowed once and never remembered,
  even when a scope is offered. If the summary cannot be checked, Allow stays off.
- **Forms.** A form (mode `form` or none) is filled in with the same strict field rules
  as a coding task's MCP form: text, numbers, switches and single or multiple choices,
  each checked before Submit turns on. The two OpenAI form modes are taken only when
  their schema is that same strict subset with no extensions or confirmation. A field
  Yardlet does not check, such as a nested object, an extension or a confirmation makes
  the form one it cannot answer; the unknown parts are never dropped to submit the rest. A browser sign-in request is
  recognized before any form mode, as the provider's client does, and only in form mode.
  As a limit of this first version, rather than the provider's behavior, an OpenAI form
  that names any approval kind (`codex_approval_kind`) is not answered here.
- **Not answered here.** Tool setup suggestions, sign-in and other links, sign-ins in the
  dot's browser, email codes, location, payment setup, device verification, approval
  kinds Yardlet does not know and tool metadata the schema does not take are shown
  with the provider's words, a reason and **Open This Dot on the Web**; a link request with
  a safe `https` address also offers **Open in Browser** (below). Yardlet sends
  no answer for them, and never answers an unknown approval as an empty form.

Before an answer is sent, Yardlet reads the request again
(`GET …/messages/{message}/elicitation?inspect=true`). It sends only if the provider
still describes exactly the request the message showed (request, thread, turn and
parameters), says it can be answered and is pending, and gives a request fingerprint.
It then claims the request in a journal shared by every window and account home of
the current user, in `~/.yardlet/personal-agent-responses/`
(`%LOCALAPPDATA%\Yardlet\personal-agent-responses\` on Windows). The journal's key is
the account, user, room, thread, turn and request; it keeps only whether an answer was
claimed and, once applied, its fingerprint, action and scope, never form values. A
request with a record is not answered again, and a journal that cannot be written
blocks the answer.

The answer (`POST …/elicitation/response` with the fingerprint and
`{action, content, _meta}`) is sent once and never retried, for every kind including the
OpenAI form modes; this is Yardlet's own choice. The login may be renewed and the
account is checked before it leaves. A failure up to then releases the claim, and the
card says the answer was not sent. From the moment the request is handed to the
network, any outcome other than an `applied` status keeps the claim: an expired login,
a rejection, a server error, a lost connection or a changed account. The card then
reads **Status unknown** with **Check status**, which reads the request and the
journal again and sends nothing. The same holds after a restart or in another window.
When the provider says the request was resolved or expired, or its acknowledgement
matches, the card closes and the record stays.

Requests are read again after the conversation is read: when it opens, on refresh and
after a change the room's subscription reports. Reads of one request are coalesced,
and nothing polls.

An option question (`message_metadata.option_picker`) shows its options under the
message, in the room or in a reply thread. Choosing one first reads again, in that
moment, where the question and its answers are: the displayed range of the
conversation for a question there, and the reply thread it belongs to, or heads,
from its latest page back to the question. The question must still be there,
undeleted, with the same option text and no answer, or nothing is sent; a read that
fails sends nothing either. The answer is an ordinary reply
to the question carrying the option's exact text and
`message_metadata.option_picker.selection`. It is kept with its request identity beside
the draft, apart from the draft and its text, which stay as they were. If delivery is
uncertain, only **Send the same answer again** with the same request identity, or
**Stop waiting** after confirming that it may have arrived, continues. Sending again
checks the question as choosing did, in the thread it was first read in. An answer
to a question in a thread is saved in a format earlier versions cannot read: they
send nothing and lock the options until the person keeps it as a backup, rather than
check it against the room alone. If the question is deleted or loses its options
meanwhile, a line above the editor says an answer could not be confirmed and offers
**Stop waiting**, without showing the question; until then other questions wait.
An answer that cannot be saved is not sent, and the same line says so, with **Try
again** to save without sending. A saved answer that cannot be read locks the options
until the person keeps it as a backup: its bytes are copied to a private file beside
it, and then the waiting record itself is removed. Each confirmation to stop waiting
names the answer it was asked for and lets no later answer go.

### Safety rules every provider's cards share

These rules sit in `PersonalAgentApprovalPolicy` and `PersonalAgentInputRequest`, above the adapters, so Dots,
Hermes and any later provider get them alike. Each is enforced both on the card and again before an answer is
sent.

- **Sensitive writes are allowed once.** An approval is a sensitive write when the provider marks it high risk, it
  is bound to one execution, its tool name (the provider's raw name and its display title both count) says it
  sends, posts, pays, buys, transfers, books, deletes, shares, invites, grants, revokes or deploys, or its
  parameters name an amount or a recipient (by the words in the parameter's raw name or display name, such as
  `amount`, `price`, `to`, `recipient` or `email`; names are split at underscores and at case changes, so
  `APISecret` reads as `api` and `secret`). The raw parameters are read even when the provider's display list
  shows fewer. Such a card never offers **Always
  allow** or **Allow this conversation**, even when the provider offers a scope, and says why; an answer asking
  for a scope is refused before it is sent.
- **A changed amount, recipient or target asks again.** A card compares its amount, recipient and target terms
  with the latest earlier request in the same conversation for the same connector and raw tool name (or site)
  that this Mac saw allowed; that answer is kept when the provider later marks the earlier request resolved.
  A list parameter is compared entry by entry, so a dropped recipient is a change. When any differ, the card
  lists each change, struck-through old value to new value, with the difference for an
  amount when both values use the same currency marks, offers no remembered scope and needs a new **Allow once**. An earlier request whose answer this Mac did
  not record (answered elsewhere) is not a baseline. Nothing about earlier allowances is written to disk.
- **Requests lapse after 30 minutes.** An approval or form stops taking answers 30 minutes after its message was
  sent (or after this window first saw it, for a provider that gives no time), or at the provider's own
  `expires_at` when that is sooner. The card shows the time left; when it passes, the card reads **Expired**, says
  that nothing was sent (naming the 30-minute rule only when that was the limit), and its input is cleared. The
  deadline is also checked when the window shows again, after each read of the request and after each answer
  attempt, so a Mac that slept does not leave an old card open. Yardlet sends no answer for a lapsed request, so the provider
  keeps its own timeout. The deadline is checked when the answer is chosen and again just before the request is
  claimed, so a click that outlives it sends nothing.
- **Secure forms keep nothing.** A text field marked `writeOnly`, or named like a password, passcode, secret,
  token, one-time code, PIN, card code or API key (by its key or its title), is a secure field: it is typed into a password field, shown as
  dots once answered, and its card says the input stays in memory. A secure form's input is cleared when it is
  sent, declined or cancelled, when its answer ends unconfirmed or the provider closes the request, when it
  lapses, when another agent is opened, when the window hides, and when the section disconnects or drops a
  provider or account. Form values are never written to drafts, the response journal, kept readings or logs.
- **Web steps hand off to the browser.** A URL request (`mode` `url`) offers **Open in Browser** with the
  address's host only for an `https` address with no spaces or control characters, no user name or password, a
  host without percent escapes, slashes or `@`, and a host that is not this computer (`localhost`, loopback);
  any other address is not opened and the card says so. If the browser cannot be opened, the card says so. Yardlet sends no answer for it; the provider sees the step finish on its
  own side.

These answers act on the provider account. Their behavior here was checked with
synthetic responses, not against the provider, and the response statuses other than
`applied` are not known in full.

## Provider boundary

Hermes Agent runs on this Mac under its own control: Yardlet starts only its CLI's `gateway attach`, reaches the
gateway at the address that command returns (the loopback address over `ws`, any other host only over `wss`) with
its ticket, refuses HTTP redirects and cookies on that connection, and reads or writes no Hermes file except the
three memory files above.

Dots currently uses private ChatGPT service routes and a legacy authentication
broker method of the installed Codex runtime. They may change independently of
Yardlet. The runtime owns sign-in and token renewal; the transport keeps access
credentials in memory and never exposes them to the presentation layer or logs.
Requests use native URLSession with no cookies or browser process, no redirects,
and an account binding checked before results are displayed. An Activity task's
record and the Outputs' task pages are read with GET requests from the provider's
execution-history host, the only other host that receives the account credential;
each request names the thread's product as the provider's app does, as a label and
never as a permission. A file on the dot's computer is read over that host's socket,
whose connection carries the credential in its protocol header and nothing else.

Opening or refreshing the section, an Activity task, or the app's watch for new messages only reads and subscribes;
it starts no model turn. The room observer's registration sends nothing but the account's credential:
no message, approval, pause or resume. A person's explicit send or answer can start cloud work on their existing dot. The
transport does not read authentication files, change the runtime's configuration,
copy credentials between account homes, or fabricate service-verification data.
Signed attachment downloads on provider storage hosts, pictures shown in place among
them, receive no account token.
Uploads go only to the dot's own room, after the room's identity and type are
checked again, with no upload URL, storage write or reservation.
Closing a preview removes only its temporary copy; a file the person saved stays.
