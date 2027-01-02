# Native harness session storage

Each harness keeps its conversations, sign-in and settings where its own CLI puts them. Yardlet keeps a link index and
its own interface state beside them, reads provider history to show it, and does not move, copy or rewrite what the
provider owns. This document describes what Yardlet stores for each task, what it reads from each harness, and the
conditions under which it changes anything. Account folders and sign-ins are covered in
[PROVIDER_CONNECTIONS.md](PROVIDER_CONNECTIONS.md).

## Task identity and storage scope

A task's row in Yardlet's index keeps three things together: the provider session ID, the storage scope it was saved in
(`SessionEnvironmentScope`) and the account binding (`connection_binding`). Resume, fork, side chat, title lookup and
every read of saved history use the values stored on the task; none of them looks up a global "current account".

- **`.native`** is the scope of every new task (`SessionRecord`, `SessionStore` and `HarnessRegistry` default to it).
  The task uses the harness's own storage environment. Codex uses the default `~/.codex`, or a native home set earlier,
  and Account Center's lookup, monitor, sign-in and sign-out look at the same home. The harness performs the actual
  authentication. Yardlet names that home in `CODEX_HOME` as the platform writes a path (`C:\Users\me\.codex` on
  Windows), and makes the folder when it is missing, as Codex makes its default home on its first run: Codex ends at
  once when `CODEX_HOME` names no folder.
- **`.yardlet`** is a compatibility scope for Codex tasks saved in Yardlet's dedicated Codex home
  (`~/.yardlet/harnesses/codex/home`). Such tasks keep that home and their provider ID when the index is restored, and
  resume and side chat forks use that home too. Their files are not moved or deleted automatically, and the
  authentication state of the dedicated home is not replaced with the native account.
- The stored scope is passed through to the Codex adapter and the actual process. A native launch uses the original home
  directly. Only a `.yardlet` task prepares, when its process starts, a snapshot of the original home's capability files
  (`config.toml`, `AGENTS.md`, skills, the plugin cache and rules) for the dedicated home; credentials, sessions,
  history, SQLite and logs never enter it. App launch and new task creation do not prepare it, and the Codex process
  that reads settings follows the native default.
- Importing native history compares the scope and the ID together. Even if the same string ID exists in a separate
  home, the wrong existing task is not chosen.
- Creating an account copies no config, authentication, history or SQLite database and leaves `sqlite_home`
  alone. An explicit Codex account switch copies only the selected thread's rollout as described below.

## Switching a task to another AI

A task can move between harnesses and keep one conversation. Each harness keeps its own session; Yardlet records which
sessions belong to the task and in what order (`Domain/TaskSessionChain.swift`).

- **Stored chain:** `sessions.session_chain TEXT`, nullable JSON of `TaskSessionChain`. It lists the task's sessions
  (`TaskSessionEntry`): harness, device, provider session ID and its storage location (scope, account binding, runtime
  path, workspace) kept together, order, the provider options last used there, created and last-used times, and the
  ranges of the task's conversation archive it covered (`TaskHandoffRange`, each from an archive sequence and item key to
  the one where the task left it). Exactly one entry is active. Rows from earlier builds have no chain, and a chain starts
  at the first switch. Earlier builds ignore the column and their saves leave it as it is. Restoring the index brings each
  chain in step with its row, and sets the archive segment of every chained task before anything else reads or writes
  the archive.
- **Top-level fields follow the active session:** the task's own harness, scope, provider session ID, account binding,
  runtime path and options always describe the session in use, so an earlier build opens the task on the last active
  session. Every save goes through `SessionStore.modify`, which brings the chain in step with those fields
  (`SessionRecord.keepSessionChainInStep`): a new provider session ID, an account change or a model change on the same
  harness updates that harness's entry rather than adding one.
- **Earlier sessions stay as they were:** switching never edits, forks or copies another harness's session. Coming back
  to a harness resumes the entry it left on the same device, account and scope, and sends only what happened since
  (`ContextBundleBuilder.buildDelta` from the range's end, `<yardlet-context source="handoff-delta">`). A first visit
  starts a new session and sends the whole conversation (`source="handoff"`). When the earlier session is gone (the Claude
  Code transcript, the Antigravity conversation or the Pi session file no longer exists), the entry is marked
  `sessionGone` and a new session of that harness gets the whole conversation from the local archive, up to where the
  switch began, so the message being sent is not also part of the context, and its range starts when the switch was
  prepared, so that message falls inside it. Before a return, Codex is asked for the
  thread; and when resuming the earlier session fails because it is gone or the harness cannot
  load sessions (`HarnessSwitchResume`), Yardlet marks it gone and starts the new session with the whole conversation
  instead.
- **Permissions carry over by stage:** the person's permission stage (asks, edits allowed, asks when risky, never asks,
  or read-only) is mapped to the target harness's own option (`HarnessSwitchPermissions`, `PermissionStage`). Muse Code
  maps "never asks" to its `allowAll` approval mode and every other stage to `onRequest`. Pi and Cursor Agent have no
  approvals and carry no stage of their own: passing through them keeps the stage the task brought in, and a task
  that starts on one of them moves to the next harness in that harness's default mode. A returning session keeps its
  own options unless the person changed the stage while another harness was working.
- **Archive, files and rewind:** the conversation archive stays one log per task. While a chained task uses a harness,
  its transcript syncs only the items inside that harness's current range, anchored at the range's start
  (`ConversationArchiveCoordinator.startSegment`), so the other harnesses' items are not marked rewound. A sync marks
  rewound only the items after the last one it still holds, so reading just the recent part of a range keeps the rest,
  and a sync with nothing in the range changes nothing. A rewind recorded while a range is in use, such as an edit,
  never goes back past the range's start. A range starts at the last item still in the conversation, so a rewind just
  before a switch does not leave it anchored to a dropped item. Each write to the archive also brings the task's segment
  in step with its chain, so a task brought back from the archive keeps its range. While a switch is only prepared,
  nothing has run on the target, so the archive follows the range of the harness the task came from
  (`AppModel.followArchiveSegment`). A Codex task's archive is written only from Codex's own thread, and a task prepared
  to move to Codex still writes the transcript of the harness it came from, also while Codex's earlier thread is shown.
  Changed files sent with a switch come from Yardlet's per-turn snapshots inside the range (`TurnScopedChangedFiles`, net of reverted
  edits). Claude Code's own file rewind is used only for turns that ran in the same Claude Code session; other turns use
  Yardlet's snapshots. In a chained task, reading a harness's saved conversation adds only the turns that are new in
  its range to the conversation shown, rather than replacing the conversation, so the other harnesses' turns stay.
- **Read from elsewhere:** a phone, a paired computer and an agent's `read_task` get the turns of every harness in the
  order they happened, also while Codex's own thread is shown. Other harnesses' turns older than the loaded part of the
  thread come with the older part. A usage limit that stopped an earlier harness offers them no accounts, reset or
  automatic continuation for the harness in use.

### Sending the first message after a switch

Before the first message goes to the new harness, Yardlet writes a journal entry with the task in the same save
(`PendingSwitchSend`): target harness, provider session ID, storage location, the message as the person wrote it with its
pictures and files, a client message UUID, a fingerprint of the whole prompt as sent (with its `<yardlet-context>` block
and file mentions), the start time, and whether a reply has arrived. A check matches only turns the provider dated after the start, so a turn from before the switch with the
same words is never taken for it. The switch is confirmed by the first reply event (assistant or reasoning text, or a started activity) or by the
end of a turn the harness completed, also when its whole answer came at once. A turn that was stopped or failed before
any of these, and a provider process that ended, make Yardlet ask the provider right away what it saved
(`SwitchDeliveryProbe`); after Yardlet itself quit, the next launch asks. A Codex program that has ended is not asked:
Yardlet starts another one for the question (`CodexProgramEnding`). A failed send and the end of its turn, which can be
told at the same moment, share one check. A turn the harness completes after the check still confirms the switch.

The harness keeps the `<yardlet-context>` block as part of that first message. Yardlet takes it off (`SentContext`)
wherever the message is shown, searched or read by another agent. When the person edits the message, the composer holds
only their words and files, and the block goes along again with the edited message.

| Harness | How delivery is checked |
| --- | --- |
| Claude Code | The transcript record saved under the client message UUID, and an `assistant` record descending from it |
| Codex | `thread/read` and `thread/turns/list`; a thread Codex never saved counts as not delivered |
| Antigravity CLI | The conversation's saved transcript |
| Others | Not checked: the switch waits for the person to say whether it arrived |

While a send is being checked, or its outcome is uncertain, the task refuses every send, including scheduled and
task messages, queueing and Claude Code shell commands (`TaskSendRefusal.switchUnsettled`). Messages already queued
wait and go out once the switch is confirmed; when the first message did not arrive, it returns to the composer ahead
of them. A queued message or shell output that is the first after a switch goes through the same journal as one sent
from the composer. Until the switch is confirmed, the task also refuses message edits, Codex's `/compact` and
reviews (from the composer, the review sheet or a phone) and Codex turn retries, because each would reach the new session without the journal; a switch in turn waits
while a message is being edited or a shell command or its output is on its way. Once a chain spans harnesses, only a
turn inside the current harness's range can be edited, so an edit never rewinds another harness's turns. When the
provider fails the send itself, Yardlet checks first and gives the message back only when it did not arrive.

- **Not delivered:** the task goes back to the harness it came from, and the message returns to the empty composer with its
  pictures and files. When the composer holds other words, it waits in the queue as a message that failed.
- **Delivered without a reply:** the task stays on the new harness and Yardlet does not send the message again; the
  same message is refused, and the next different message confirms the switch.
- **Replied:** the switch is confirmed.
- **Uncertain:** nothing is sent again until the person decides (`AppModel.resolveUncertainHarnessSwitch`).

`HarnessSwitchKillLiveTests` (run with `NHC_SWITCH_KILL_LIVE=1`) kills the real Claude Code, Codex and Antigravity CLI
processes before the send, right after it, once the request is saved and after the turn, and checks that each verdict
matches what the provider saved and that the message ends up saved once.

### Choosing another AI and what goes with it

In the new design, the model picker of an existing task lists the harnesses with their remaining limits, read for the
account a return would use (`AppModel.harnessSwitchConnection`). A harness that needs sign-in or has no limit left says
so on its row and opens the Account Center instead (`HarnessSwitchChoice`). The picker stays reachable on a harness
that offers no model menu. Choosing a harness while a turn runs or an approval waits only plans the switch, in memory
on the composer draft (`TaskComposerDraft.plannedSwitch`): queued messages wait, and the switch is prepared when the
task settles (`AppModel.taskMayHaveSettled`), or when any action on a queued message lets go of it: the queue says so
whenever a claim ends (`FollowUpQueueStore.finish`, `claimDidEnd`), so no path can leave a plan waiting. The draft marks the switch as starting until it has finished
(`TaskComposerDraft.startsPlannedSwitch`) and holds settings changes meanwhile. Nothing in the queue moves while the
switch is planned or starting, including "send now", "stop and send" and steering into the running turn, also from
Codex's composer, which queues the message instead (`AppModel.waitsForPlannedSwitch`). A queued message that was
already on its way asks again after every wait before it reaches the agent (checking files, connecting, saving the
journal, taking back a message Claude Code held), and one that meets a plan stays in the queue once, pending, so the
first queued message goes to the new harness. A message Claude Code gave back is pending again at once, before
anything else is awaited. Codex's composer checks for a plan also when no turn is running, before it starts one or
refuses a steer, and a turn it marked as started for the message ends again when a plan stops it, also when the
turn it followed ended while it looked, whether the plan came before or after the look. A switch journal written just before a plan turned up is taken back to prepared, only when it still
holds that message's id (`AppModel.takeBackHarnessSwitchSend`); when that save fails, the message was never handed to
the agent, so it stays pending and the composer shows the save error. The message's id stays on the draft
(`TaskComposerDraft.untakenSwitchSend`), and the next choice of a harness, send or queue step takes the journal back
first (`AppModel.retakeHarnessSwitchSend`), so the task recovers once saving works again, without a restart. Output of a Claude Code shell command that is
still to be delivered goes before a planned switch without waiting for the queue, and planning a switch or resuming a
paused queue starts it, so the three never wait on each other. When the planned switch fails, the plan stays and is
marked as failed (`TaskComposerDraft.plannedSwitchFailed`): the queue keeps waiting and the composer shows why, and
nothing starts it again until the person chooses a harness again or cancels the plan
(`AppModel.endPlannedHarnessSwitch`). The failed mark is cleared only once the chosen switch or cancel has been saved,
and choosing a harness while the task is busy is refused. Choosing a harness while the plan is failed marks the switch
as starting, as a planned switch does (`TaskComposerDraft.dropsFailedSwitch`); cancelling the plan meanwhile takes effect
once that save is over: the task is put back as it was, and only once that is saved are the mark and the queue let go. While
a switch is starting, choosing the harness the task is on cancels the plan in the same way, and choosing another one is
refused as busy (`AppModel.chooseHarnessForNextMessage`), so two switches never run at once. A retry that goes
back to the harness the task came from (`AppModel.cancelHarnessSwitch`) is put back the same way when it is cancelled
meanwhile. Until then a new message from the person goes back to the
composer with that reason, also while the chosen switch is being saved. A failed plan is saved with the drafts (`ComposerDraftSnapshot.heldSwitches`), so after a restart the queue
still waits and nothing continues the task on its own. A queue that waits for Claude's usage limit to reset goes on as
soon as another harness is chosen, and waits again when Claude is chosen again before the reset
(`TaskContinuationCoordinator.usageLimitHold`). Archiving the task drops the plan and its failed mark
together (`TaskComposerDraft.clearPlannedSwitch`), as every path that lets go of a plan does, and no
switch can be chosen while the last one is unsettled. Choosing the harness the task came from before anything was
sent cancels the prepared switch (`AppModel.chooseHarnessForNextMessage`). The plan and the choice of what goes are let
go only once the switch or the cancel has been saved. Choosing a third harness replaces a prepared switch in one save,
worked out in memory from the task as it was before the first switch (`AppModel.switchHarness`), so a failed save
leaves the first prepared switch as it was. It reads what the first harness's own app added meanwhile under that
harness's session, as the first switch did, also a Codex thread (`AppModel.preparedSwitchOrigin`), so the new handoff
carries it. A switch saved after its plan was cancelled is undone by saving what was
there before; when that save fails too, the switch counts as failed: a message waiting for it is given back, the
composer shows why, and the plan is kept as failed on the harness the task was on, so the queue keeps waiting. Nothing moves a task to another harness on
its own: "Continue with another AI" on the limit banner and limit card only opens the picker.

- **What goes:** preparing a switch builds the handoff once and keeps it on the pending switch (`PendingHarnessSwitch.carry`,
  `HarnessSwitchCarry`) and on the target's range (`TaskHandoffRange.handoff`), so the conversation can later show what
  was sent. It is built from the conversation archive; a task that was never opened on this computer, as when a paired
  device changes its AI, enters the archive first. Before sending, the person can view it and choose the key record, a
  short summary (a 4,000-token budget) or nothing (`HarnessSwitchContextMode`, `AppModel.setHarnessSwitchMode`); the
  choice rebuilds the context from the archive up to where the switch began, and a return that has to start a new session
  keeps it. Changing the choice is a settings change (`FollowUpQueue.changeSettings`). The choice is also noted on the
  draft at once
  (`TaskComposerDraft.switchMode`), and every send applies it before shaping the message
  (`AppModel.applyChosenHarnessSwitchMode`); when it cannot be saved, the message is not sent and comes back to the
  composer with a note, so a failed save never sends the whole record. A switch prepared before the handoff was kept
  (`PendingHarnessSwitch.carry` is missing) offers no choice, and a choice found for it stops the send in the same
  way, also when the return's session cannot be loaded: such a switch does not start over with the whole record
  (`AppModel.harnessSwitchStartsOver`), and the task stays with the harness it came from. The count of left-out
  messages counts only the person's own; replies that were left out are told once, in the record where they are missing.
  When the target gets Yardlet's tools, the record says how to search the rest.
- **Files and images:** files from earlier messages go by their paths. The images of the person's own last message
  (after the return point, and still readable files on disk) are attached again when the target takes images
  (`HarnessComposerInputPolicy.carriesImages`, with the image input the connected agent reported) and when something
  goes with the message, also from the queue; otherwise only their paths go, and the preview says so.
- **Delivery the person decides:** when a send is uncertain, the composer asks whether to stay with the new harness or
  go back. Staying counts it as delivered without a reply, so the same message is still refused; going back takes the
  message out of the conversation and the archive and returns it to the composer. The journal keeps the id of the
  message's entry (`PendingSwitchSend.transcriptEntryID`), so going back removes that entry and what followed it,
  however long the new harness took to start. The entry goes only once the task is saved on its first harness; when that
  fails, the conversation stays and the question is asked again. One answer settles a switch: a second one made
  meanwhile, here or on another device, does nothing. Neither choice sends it again
  (`AppModel.keepHarnessSwitch`, `AppModel.undoHarnessSwitch`). A message that arrived without a reply is not offered
  a way back.
- **In the conversation:** a divider marks where each harness took over or picked up again, with a read-only view of
  what was sent then (`HarnessSwitchMark`), also in the home reply drawer, the side panel and archived tasks. With the
  new design off, none of this is shown.
- **Codex in a chain:** Codex draws its own thread, so a chained task shows the other harnesses' turns beside it, by
  time (`ChainedConversation`). An entry belongs to Codex when its id is one of the Codex thread's entries or its time
  falls in a Codex range. Codex's saved transcript keeps those turns, also when the app quits, and leaving Codex adds
  its turns to the transcript the next harness shows. The saved transcript holds only its latest entries, so when a
  chained task's conversation is read again (`AppModel.restoreChainedHistory`), and when an archived chained task is
  opened, the messages it left out are read back from the conversation archive by their ranges
  (`TaskHandoffRange.start`, `end`; `ChainedConversation.archivedEntries`): on Codex, the other harnesses' ranges, also
  before Codex's thread has been read; on any other harness, every range. An archived task whose harness has no history
  of its own to read, such as Pi, is read from the saved transcript and the archive. Only the person's messages and the
  agents' replies come back this way, not tool calls. Beside Codex's thread those turns offer no edit, retry or fork. An
  entry or a turn without a recorded time keeps its place in its own harness's order, and turns older than the loaded
  part of Codex's thread wait until its earlier turns are loaded.
- **Dividers and the merged order:** Codex dates its turns to the whole second, so a Codex turn that seems to start
  up to a second before its range is taken to start with the range (`ChainedConversation.codexTime`): for the Codex
  divider, only for turns of the Codex thread; in the merged order; and for Codex entries kept in a transcript or
  read back from the archive from a Codex range; entries from other harnesses' ranges keep their time. A turn of the
  harness before the switch stays above the divider, even at a whole second. An entry takes the time either list gives
  its id. One without a time sorts just after the entry before it in its own list, and one before the first timed entry
  just ahead of that entry, worked out before the two lists drop their shared entries. The Codex entry ids and the
  divider places are kept for the last few inputs they were worked out for, keyed by every turn's id and start and, for
  the dividers, whether each turn is Codex's, so two windows on different tasks do not make each other work them out
  again.
- **Whose words are whose:** only the ranges of the session that is shown count, so the words of an earlier session of
  the same harness that is gone stay. Everything from before a task's first switch belongs to its first harness, also what
  was said before an import (`TaskSessionEntry.ownRanges`). Codex dates its turns to the second, so a time without a
  fraction counts from the second in which the range begins.
- **A long conversation that is left:** Codex's thread and a Claude Code conversation are loaded from their newest turns
  on. Before the first switch away Yardlet loads earlier ones too, until the saved transcript's limit of 500 entries is
  reached (`AppModel.keepCodexTurnsInTranscript`, `readEarlierClaudeTurns`).
- **In the archive:** archiving a chained task keeps its saved transcript (`TranscriptSnapshotWriter.keepSaved`), because
  a harness's own history holds only what was said with that harness. An archived task joins the saved transcript, the
  older messages of the conversation archive and the harness's own history (`ArchivedTaskReading.keep`), and shows the
  first two alone, then with the harness's own older messages too, when its history cannot be read or has no times. Bringing the task back reads the saved
  transcript again, and deleting the task removes it.
- **On Windows:** the picker's column and note (`WinUI/DesignModelPicker.swift`, `DesignPickerNote.swift`), the bar and
  the delivery card (`TaskHarnessSwitch.swift`, `DesignSwitchHeader.swift`), the view of the record
  (`DesignHandoffDialog.swift`, drawn by `DesignHandoffText.swift` from the same sections, `HandoffRecord`) and the
  divider (`DesignSwitchDivider.swift`) follow the Mac's; no released Windows app shows the new design yet. A task on a
  paired computer uses the same parts through `WinUI/RemoteHarnessSwitch.swift` (docs/REMOTE_PROTOCOL.md §15.39): the
  record is asked for when it is opened, and an AI that only the host can make ready stays in the list, turned off with
  its reason and still within reach of the keyboard, so a screen reader can say why. Places go to the next harness as Windows writes them
  (`ConversationArchiveAttachment.programLocation`). A picture in a folder that may be slow to answer, such as one on the
  network, is looked for off the main thread for at most two seconds and left out when nothing comes
  (`HarnessSwitchImages`).

### Turns made in the harness's own app

Before a switch, Yardlet reads turns the person added to the session outside Yardlet, so the context includes them
(`NativeAppTurnReading`, `AppModel.readNativeAppTurns`):

| Harness | Source |
| --- | --- |
| Claude Code, Antigravity CLI | The provider's saved transcript |
| Pi | The session JSONL file (an absolute path to a regular `.jsonl` file), following the current branch from its last entry (`PiSessionFileReader`) |
| Codex | `thread/read` |
| OpenCode, Kimi Code, Grok Build, Hermes, Kiro CLI | ACP `session/load` replay, when the agent offers `loadSession` |
| Muse Code | `muse export --session <id>` into a private temporary folder, up to 64 MiB (`MuseSessionExportReader`) |
| Cursor Agent | None: its CLI offers no export or history read |

A turn is added once: Yardlet compares the saved requests with those already shown or archived in the harness's
range, and when the provider's read is only the recent part, with the last request shown. Turns saved without a time,
as ACP replays them, and turns dated before the harness took the task up last (while another one had it, or in an
earlier use whose turns Yardlet had not read then) are dated when Yardlet reads them, so that they fall in the current
range and are archived once.

`NativeAppTurnReading.readsNativeAppTurns` is false for a harness with no source, so the switch can say that turns
made in that harness's own app are not included.


## Continuing after a task folder is removed

On the Mac and on Windows, the composer keeps the unsent message when the task folder is missing. If Git can check out the recorded
worktree branch at the original path, the banner offers **Recreate worktree** first. For a plain folder or a worktree
whose branch is gone, **Recreate empty folder** creates the directory inside its existing writable parent. The next
message resumes the original provider session in that folder. Recovering the directory does not recover deleted files.
On Windows the directory is made only on a local drive, never inside Windows' own folders or beside the users' folders.

A Claude Code task whose session the Claude app has moved to another folder goes there on its own, without the banner
("Following the session list" below).

When Windows has moved Documents, Desktop or Downloads since the task began, as OneDrive's folder backup does, and the
task's folder is found in the new place, the banner's first offer is **Use the moved folder**. Yardlet moves nothing
itself, and a working task gets no such offer. New chats go to the new place within a few seconds.

The banner also offers the recorded repository when it exists, a folder picker, and a button to archive this task.
When Codex confirms it can resume the same thread in the chosen folder, the task keeps its ID, storage scope and account.
Saving the new folder preserves concurrent edits to the task. If attachment fails after that save, the next send
retries the same thread.
Other continuations open a linked task on the source account. Its first message carries the available conversation
as context. The original task keeps its history and draft.

**Archive tasks with missing folders** in the command palette checks all listed tasks. The same command in a project's
sidebar menu checks that project. The confirmation shows the eligible and skipped counts. On approval Yardlet checks
the candidates again and archives idle tasks whose folders are still missing. It skips folders on disconnected
volumes, on Windows a drive or network share that is not there. Tasks with active work or schedules stay listed. Archiving this way leaves any surviving part of a
worktree in place.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/missing-task-folder-dark.png">
  <img src="images/missing-task-folder-light.png" width="720" alt="Missing task folder banner with recovery and archive actions">
</picture>

## Choosing an additional account

When the person chooses a separate account for a task, the task stores the harness, the model provider and the account
home in the nullable `connection_binding` (`ProviderConnection`), together with the provider session ID and the scope.
The binding holds routing metadata only; sign-ins and secrets stay in the harness's own store. A task whose binding is
null uses the harness's default sign-in and the storage described above. Creating a task under a separate account copies
no native authentication or conversation files. Resume, fork, side chat and title lookup follow the stored binding, and
changing the default account for new tasks does not change existing tasks.

`ProviderConnection` also has a `credentialSelector` field, for one account inside a credential store that several
accounts share. No built-in harness chooses an account that way, so `ProviderConnection.validate(for:)` rejects a
binding whose selector is not nil, and creating, attaching or rebinding a task with such a binding fails. The field
stays only so that a saved task's binding is written back exactly as it was read.

**Codex account switch.** Only a native task with a saved thread can switch homes. The legacy dedicated
scope stays isolated. After detach, `CodexAccountRollout` finds the thread's unique rollout in `sessions`
or `archived_sessions` under the source home. It copies the bytes of the JSONL or Zstandard file into
`sessions/YYYY/MM/DD` in the destination, using the date in the filename. The write uses a temporary file
and atomic replacement. Older copies of that ID in other locations or formats in the destination are removed.
The active source wins on each return trip. No other thread moves. Each App Server owns its local index.

The source stays intact. A missing or ambiguous source, a busy writer or a failed copy leaves the original
binding in place. Yardlet restores that binding if the new App Server cannot resume the same thread.
A return to the default login stores a null binding. Task ID, workspace, drafts and reading position
belong to the same Yardlet task throughout. See [Provider connections](PROVIDER_CONNECTIONS.md) for
the limits of cross-account replay.

Removing a saved Codex account can first move all its tasks to the default login or to another saved Codex
account with a different home (see [PROVIDER_CONNECTIONS.md](PROVIDER_CONNECTIONS.md), "Removing an account").
Listed tasks switch as above. An archived task's rollout is copied the same way before its binding changes, into
`archived_sessions` in the destination when Codex itself archived the thread and into `sessions/YYYY/MM/DD`
otherwise, so unarchiving it later finds the conversation under the new login after the source is gone. An archived
task whose thread another task already holds under the destination login does not move, so that task's rollout is
never replaced. A task that never started a thread changes only its binding. An open side chat is not moved or
counted; it keeps running in the source home, which removal from the list leaves in place.

**Claude account switch.** A task's binding changes only
when the `projects` folders of the two account folders resolve to the same real folder (`TaskAccountSwitch`,
`ClaudeConversationStorage`). The history is then already in the same place, so nothing is moved or copied, and the
provider ID, scope and history location stay the same. Reading Claude history follows only the one `projects` link
directly under the config folder, and rejects links and FIFOs below it. Removing a saved Claude account can first move
all its tasks, archived ones included, to another signed-in Claude account sharing that directory, including a different address or organization. Only
the binding changes (see [PROVIDER_CONNECTIONS.md](PROVIDER_CONNECTIONS.md), "Removing an account").

**Automatic account assignment.** Child tasks an agent starts (`create_task`), subagents (`run_agent`), suggestion
chips the person starts and new tasks the person starts while the new-task account menu says Automatic
(`ProviderConnectionStore.startsNewTasksAutomatically`) begin on one of the harness's accounts in automatic assignment
(`AccountRouting`). The chosen
account is stored from the start as the new task's `connection_binding`, together with the provider session ID and the
`.native` scope, and later resume, fork and title lookup follow that binding. The account, history and scope of existing
tasks do not move. Unless the person says otherwise, assignment uses the default sign-in and the accounts that keep
their conversation history in the same place (`ProviderConnectionStore.isInAutomaticAssignmentByDefault`). A child task
started under a Claude account folder whose `projects` links to the default `~/.claude/projects`, as Session Switch's
account folders do, therefore stays in the same history whichever account it uses, and the account switch above still
works for it. A Codex, Kimi Code or Grok Build sign-in in a separate folder (`CODEX_HOME`, `KIMI_CODE_HOME`,
`GROK_HOME`) has its own history, so it is not used until the person includes it. An account whose tasks are moving to another of its folders before it leaves the list is not used either.
Antigravity CLI's accounts are never used, whatever Yardlet has stored, because Antigravity's consumer terms don't
support automated account rotation (`HarnessConnectionCapabilities.allowsAutomaticAssignment`): its tasks start on the
account the person chose for new tasks, its new-task account menu offers no Automatic, Settings › Harness Accounts has
no item to include its accounts, an agent may name only that account, and nothing moves its tasks to another account.
Of those, only an account that offers the task's model is picked: one whose own model list, as its CLI last reported
it, leaves out a model another account's list names is passed over however much room it has (see
[AGENT_BROWSER_TOOLS.md](AGENT_BROWSER_TOOLS.md), "Models one plan offers"); a schedule's run and a task moving off a
spent account then keep their account rather than go to one that would refuse the model.
Claude Code lists its models by family ("Opus") with the exact model beside it (`resolvedModel`). Yardlet shows the
version too (`HarnessModelOption.exactName`): "Opus 5.5", and "Default (Opus 5.5)" for its default. A name that is not
the family's own, such as one the person configured, stays as it is.
Model menus open with the last saved choices and refresh the account's list on first use after launch and after
15 minutes. Concurrent reads for an account share one request, including reads from `list_accounts`. A menu showing
another account's saved choices still reads its own account. Codex reuses a running App Server for the same runtime,
storage and account when one is available.
No authentication or history files are copied and no account folder changes. The reason for each
assignment is kept in the Yardlet file `~/.yardlet/account-assignments.json` (task ID → account ID, window and time).
An account with a limit window at or under 10% left is nearly spent, and is picked only when every account is. Of
those, the one that frees up first wins among accounts with something left in every limit. If all are exhausted,
the composer can preview the first to free up, but automatic delivery stops
(see [Provider connections](PROVIDER_CONNECTIONS.md), "Before sending at a plan limit").
Assignment stays within the harness: when every account is nearly out, an agent's tool result names the other harnesses
with room and the agent chooses (see [AGENT_BROWSER_TOOLS.md](AGENT_BROWSER_TOOLS.md), "Room on other harnesses").

**Schedules and nearly spent accounts.** A schedule's run starts on the account the schedule names, or the one new
tasks start on, unless that account's last reading says it is nearly spent (a limit window at or under 10% left, as
`AccountRouting` counts it). A new-task run then starts on the account `AccountRouting.pick` picks among that account
and the accounts in automatic assignment. A run that continues a Claude task first moves the task, as Continue with
another account does, to the account picked among its own and the accounts that share its history, are in automatic
assignment and are signed in; only the binding changes, and the provider ID, scope and history stay. When every account
is nearly spent the run goes to the account automatic assignment then picks, as above. A run with no other account, or
whose move is refused, keeps its account and can proceed while it has quota. So does a run to a task that a move would have to wait for (background work,
hosted runs, a message on its way), since moving closes its CLI; a run to a task that already waits to move sends its
message after that move. While Settings › Harness Accounts moves tasks to an account with room, a continued task
whose prompt cache still lives (its last activity less than an hour ago) stays until exhausted, since moving it would
make the other account process its whole conversation again; a limit that stops it moves it then (see
[PROVIDER_CONNECTIONS.md](PROVIDER_CONNECTIONS.md), "Moving tasks to an account with room"). The schedule's own account
does not change. The run's line in the schedule's history and the task's hover card name the account it went to and
the one it replaced.

**Account folders, found sign-ins and removal** (see [PROVIDER_CONNECTIONS.md](PROVIDER_CONNECTIONS.md), "Account
folder shape, finding sign-ins and removing accounts"). A Claude account folder Yardlet makes for a new sign-in links
`projects` and the other shared entries to the default folder, so that account's tasks write to the default sign-in's
history from the start and can switch accounts as above. Existing tasks' history, scope and account do not move. Sharing
a folder that kept its own history ("Share With the Default Folder") only adds links; when its `projects` already holds
conversations, that folder stays as it is, and its tasks keep reading their own history there. "Remove from List"
neither clears nor changes a task's `connection_binding`: the task goes on in the same folder with its stored binding and
scope. "Sign Out and Delete" is offered only for a folder Yardlet made, and only when no task uses it. Importing a
conversation from a found folder (another `CLAUDE_CONFIG_DIR` or `CODEX_HOME`) saves that folder as an account first;
the new task points at the native session ID with that binding and the `.native` scope, and the history stays in its
folder. Codex, Kimi Code and Grok Build account folders keep their own history.

## Yardlet's own records

Yardlet keeps its link index in `~/.yardlet/session-index.sqlite3`, together with drafts and read caches. This data is
separate from the harness's native conversations and session IDs. `~/.yardlet` is the person's alone: Yardlet makes it
with mode 0700 and sets that mode again at each launch (`YardletProduct.storageRootURL`), so the Mac's other accounts
read nothing in it, whatever mode the files inside have.

- **When the index cannot be opened at launch:** Yardlet does not know which tasks exist, so it runs with an empty task
  list and keeps every record it would keep beside the index (window layout and tabs, projects, schedules, drafts, task
  view state, read caches) in memory until it quits (`AppModel.storageUnavailable`). The launch work that compares saved
  state with the restored tasks (continuing cut-off turns, armed continues, schedules, following the session list) does
  not run, and the window says why until Yardlet is restarted. None of those records on disk change, so the next launch
  that opens the index finds them as they were. Settings and sign-ins are used as usual.
- **Saves of one task take turns** (`SessionStore.inTurn`): a save, archive, restore or deletion of a task begins once
  the one before it has ended, so of two changes that come close together the later one is the one the next launch
  finds. Different tasks do not wait for each other.
- **Idle compactions:** `sessions.idle_compactions TEXT`, nullable: the boundary or failed command output UUIDs for
  the latest 50 compactions Yardlet made while a Claude Code task was idle (Settings › General › Idle compaction), kept
  with the task's fields (`SessionRecord.idleCompactions`) and cleared when the task is deleted. Claude Code's records
  cannot tell such a compaction from a `/compact` the person sent; this list is what lets a read show it as it showed
  live. Existing rows keep none, and earlier builds ignore the column and their saves leave it as it is.
- **Results a parent read:** `sessions.parent_read INTEGER NOT NULL DEFAULT 0`: 1 while the task's unread result is one
  its parent task already read (`SessionRecord.isParentRead`; docs/AGENT_BROWSER_TOOLS.md, "Session tools"), so
  attention no longer counts it while the sidebar's unread mark stays. It is 1 only together with `unread`: the person's
  read clears both, and the next unread result no parent read sets it back to 0. Existing rows read as 0, and earlier
  builds ignore the column and their saves leave it as it is.
- **Read cache:** `~/.yardlet/transcripts/<task UUID>.json` keeps the newest 500 `[TranscriptEntry]` of every harness's
  task. A save while the task streams (about once a second) adds only the entries that are new or changed to
  `<task UUID>.jsonl`, one `{"entry":…}` a line after a first line `{"snapshot":<bytes>}` naming the size of the `.json`
  it follows, and `{"from":<entry ID>}` when older entries drop out. Reading applies the lines to the `.json`, and
  ignores the `.jsonl` when the size differs (an older Yardlet rewrote the `.json`, which it reads alone) and from an
  unfinished line on. The `.json` is written whole again, and the `.jsonl` removed, once the `.jsonl` is as large
  (at least 64 KiB), or when entries other than the oldest are removed or reordered (a rewound conversation).
  Deleting the task deletes both files.
- **Conversation archive:** `~/.yardlet/conversation-archive.sqlite3` (on Windows
  `%LOCALAPPDATA%\Yardlet\conversation-archive.sqlite3`, WAL mode, separate from the 500-item read cache and provider
  files) stores full local conversation history for tasks started in Yardlet and tasks explicitly opened in Yardlet
  (`SQLiteConversationArchiveStore`, `ConversationArchiveCoordinator`). Tasks that only appear in a task list, import
  catalog, hover prefetch, or search result are not archived, and startup performs no bulk backfill. User messages and
  agent replies are stored verbatim after secret redaction (`CredentialText.scrub`); tool calls store the tool name,
  key arguments, and outputs truncated to 16 KiB keeping head and tail; attachments store only file locations and
  metadata without copying bytes or inline data URLs. Edits and rewinds append revision records rather than silently
  overwriting or removing prior archived items. Writes run off the main thread in proportion to changed entries.
  Search indexes only what it should find (`Store/ConversationArchiveIndexing.swift`): person messages, agent replies,
  plans and notices in full; a tool call by its name, its key arguments (the first line of each top-level JSON
  argument, or the lines of plain-text arguments such as a command, a list of changed files or `path:` fields, taken
  before the arguments are shortened for storage and limited to a few hundred bytes), its attachment locations, and
  for a failed call the first line of its error. Tool output and reasoning stay in the stored record but are not
  indexed, so abandoned reasoning never comes back as a search hit. The indexed text is kept beside the record only
  where it differs from what the record itself yields; a search hit's snippet is otherwise taken from the record.
  The bigram index refers to a task by its integer row in `archive_tasks`, and a deleted task's row number is never
  given to another task. An archive written with the first schema is upgraded the first time it is opened, on the
  archive's own queue rather than the main thread, while later writes wait in that queue
  (`ConversationArchiveMigration`). The upgrade first empties the old file's write-ahead log and holds its write lock,
  so another program writing to it stops the upgrade instead of racing it. The new file is built beside it under a
  name of its own (`conversation-archive.sqlite3.upgrading-<id>`), compared with the old one task by task and item
  by item (order, payload, edit history, the index of what stays indexed, and any text not kept), and moved over it
  only after the comparison passes and only while no rollback journal or unwritten log remains beside the old file.
  The move waits up to ten seconds for a program that holds the old file for a moment, such as a virus scanner on
  Windows. An upgrade cut short, refused or found unequal leaves the old file and its companion files as they were,
  and is begun again from the start at the next launch; one that failed only because a file was held also when the
  archive is next needed, ten minutes later at the earliest and twice as long after each further failure, up to about
  five hours. When the comparison found the copy unequal, `conversation-archive-upgrade.json` beside the archive keeps the
  app's version, which comparison failed and the old file's size (`ConversationArchiveUpgradeFailure`, nothing of a
  conversation), and the upgrade is tried again only by another version of Yardlet, or once the old file's size has
  changed by more than a tenth. A build without a version keeps no such file.
  An upgrade begins only with free space for three times the old file on its volume (the new file, and the working copy
  and rollback journal of its `VACUUM`); with less it is put off in the same way, and when the free space is not known
  it goes on.
  While the archive is being upgraded or cannot be opened, `read_task` searches and pages the conversation in the
  task's own records, as for a task the archive does not hold, and says that these may hold less than the archive. When
  they hold nothing, it answers that the archive could not be read.
  What could not be written, for example while another program holds the file on Windows, is written whole with the
  conversation's next message. Quitting waits only briefly for the archive and closes it. An archive of a newer schema
  version is neither read nor changed. A file SQLite finds damaged on a second look is set aside once and a new
  archive is begun.
  Deleting a task removes its archive records. Until that is done, the task's id stands in
  `conversation-archive-deletions.json` beside the archive (`ConversationArchiveDeletions`, task ids only), so a deletion
  the archive could not take before Yardlet quit is done when the archive is next open, and tried once more ten minutes
  later if it fails then; a task that comes back leaves the list, and a damaged list is passed over. Removing a
  provider's native transcript leaves Yardlet's archive intact. Local keyword search (`Store/ConversationArchiveSearch.swift`, `Store/ConversationArchiveStore+Search.swift`)
  uses a portable SQLite B-tree bigram index across macOS, Linux, and Windows without FTS5, scoped to a single task or
  a caller-specified set of allowed task IDs. It supports partial matching across multi-term queries, Korean particle
  stem tolerance for 3+ character Hangul terms without a dictionary (while preserving 1-2 character Korean, CJK, and
  Latin matching), and rarity-weighted IDF ranking: exact phrase matches rank first, followed by higher rarity-weighted
  term match scores, with direct person messages (excluding delegated task messages, scheduled prompts, and notices)
  breaking ties ahead of agent or tool items, and newer items breaking remaining ties. Each hit returns its 0-based
  position, sequence, timestamp, speaker, and a ~600-character scrubbed context snippet centered on the rarest matched
  term, and `loadItems(for:range:)` reads neighboring items around any returned position.
- **Deterministic context bundle:** When handing off a conversation or opening a non-native side chat or continuation,
  `ContextBundleBuilder` (`Domain/ContextBundle.swift`) builds a deterministic, local-only `ContextBundle` from
  `ConversationArchiveItem` records (or the archive store), live `TranscriptEntry` lists, `CodexTaskState`, or legacy
  `SideChatContext` messages with no model calls. `SideChatContext` builds on the same engine (`contextBundle` is
  stored optionally alongside existing fields so earlier `inherited_context` rows keep decoding and rendering through
  the same path). Each handoff bundle emits five ordered sections: the initial request, the person's follow-up
  instructions and decisions in chronological order, recent conversation turns, modified file paths, and a short note
  on the local history. Modified paths come from successful file-modifying tool calls and from the paths each archived
  tool call keeps in its `diffPaths` metadata (its diffs, and the paths read from its full input before the input is
  shortened for storage), so ACP agents and large writes keep their files after the archive round trip; a caller can
  add the files its own snapshots saw change while that agent worked (`additionalChangedFiles`). Paths are merged in
  order without duplicates after a lexical `.`/`..` cleanup that does not touch the file system. The history note
  names `read_task` with `task_id: "self"` and a `query` only when the receiving session has Yardlet's tools
  (`ContextBundleConfiguration.hasYardletTools`); bot handoffs and other-AI seeds have none and leave it out.
  Additional ordered sections
  can be plugged into the bundle through `ContextBundleAdditionalSection` placement slots. Person messages stay
  verbatim after `CredentialText.scrub` and are never shortened or truncated. In any message, a line that opens it or
  follows a blank line and reads like the bundle's own structure (a section title, a speaker, an omission) gets one
  leading backslash, and the preview takes it away again (`ContextBundleStructure`), so a message cannot start a
  section or speak as someone else. Whenever a trimmed direct person message
  is at most 20 characters, the last paragraph of the immediately preceding turn's final reply is attached above it so
  short confirmations keep their referent. Only messages written directly by the person and Yardlet-verified
  `person_quotes` embedded in `TaskMessage` envelopes count as the person's own words for `Person's Instructions and
  Decisions` and person-priority retention; delegated instructions from a caller task are labeled with the sender task
  name (and may serve as `Initial Request` in a child task without being classified as direct person decisions), while
  child-task, peer-task, scheduled-task, background-notification, and external-agent messages are placed in `Recent
  Conversation` and evicted alongside agent replies before any of the person's own words. Within every completed turn,
  only the final assistant reply is kept and earlier intermediate turn narration is dropped (with the dropped count
  recorded in `ContextBundleManifest.excludedIntermediateAgentReplyCount` and `omissions`); intermediate assistant
  replies are preserved only for an unfinished final turn. Reasoning blocks, raw tool outputs, system notices, and
  approval/permission state are excluded. The token budget (default 16,000 tokens via the portable UTF-8/scalar
  estimator) is filled in this order, the same for task handoffs and bot bundles. When everything fits, the bundle
  keeps its full shape, with the person's messages also shown in place in the recent conversation. Otherwise the
  recent conversation keeps only replies, since the person's words are already in their own sections: the last agent
  reply always stays, as its end when it is longer than a quarter of the budget (4,000 tokens) and the whole does not
  fit; the person's words
  come next, and only when they, that reply and the essential additional sections (priority 100 or higher, such as a
  bot's role) do not fit the budget may the bundle stretch up to twice the budget (32,000 tokens). Changed files,
  other additional sections and earlier agent replies or non-person task reports then fill what is left, newest
  first, but never past the base budget: past it, those sections go and the file list keeps only its newest eighth
  of the budget. If the bundle is still over its limit, the file list shrinks further before any person message
  goes; only when the person's words alone exceed the doubled budget does that newest eighth stay while the oldest
  follow-up person messages are dropped, preserving the initial request. Omissions are recorded both in the
  rendered text and in the structured `ContextBundleManifest` (section breakdown, included/omitted counts such as
  `omittedUserMessages`, omission records, and token estimates). Older serialized `ContextBundleManifest` payloads
  without `excludedIntermediateAgentReplyCount` decode with zero for backwards compatibility.
- **Context since a switch:** When a task returns to a session that already holds the earlier conversation,
  `ContextBundleBuilder.buildDelta` bundles only the conversation that follows the last item first stored at or before
  a given sequence (older history paged in later, and new versions of earlier items, stay out) under `Intervening
  Instructions and Decisions`, `Intervening Conversation` and `Changed Files`, with no initial request and no history
  note unless the same budget rules dropped something and the session has Yardlet's tools. The last agent reply before
  the boundary still pairs with a short first reply after it, and attached `<yardlet-context>` blocks are stripped
  as everywhere else.
- **Codex read cache entries:** Entry IDs are name-based
  UUIDs (v5) made from the thread, turn and item IDs, so they are the same at every checkpoint; the message that opened a
  turn is named from the turn ID alone. A reading position saved while the task was detached therefore connects to the
  Codex turn ID once it attaches (`ConversationAnchorResolver`). Random IDs in older caches are still read, and are
  rewritten with name-based IDs at the next checkpoint. The two bookmarks `transcript` and `codex` in the task view
  state (`Yardlet.taskWorkspace.<id>`, version 1) keep their format. The error of a failed turn is an entry of its own.
  Codex saves a turn its program was cut off in as interrupted, without a reason. Whenever the thread is read again, also
  when the task goes on, such a turn therefore stays failed with the error that was shown or is in this cache
  (`SavedCodexTurnEnding`).
- **Codex timeline cards:** cards missing from Codex history (commands, file changes, tool calls, image generation and
  the answers of interrupted and failed turns) are kept in `~/.yardlet/codex-timeline-items/<task UUID>.json` as
  `[CodexPersistedTimelineItem]` JSON, the latest 500 cards per task. At launch, a value still left under the older
  preference key (`NativeHarnessClient.codexTimelineItems.<task UUID>`) is moved to the file unchanged and the key is
  deleted; if the file already exists, the file is kept. Archiving or deleting the task deletes the file. A streaming
  task saves its file about once a second and whenever a card changes, so only the cards that changed since the last
  save are encoded again and joined with the rest (`CodexEncodedCards`); what is kept for that goes a minute after a
  task stops saving, with the next save of another.
- **Messages that joined a running turn:** read cache entries of every harness have an optional field
  `joinsRunningTurn` (Bool). It is written as `true` only for a follow-up message that Claude Code, or Antigravity with
  "Send now in Antigravity tasks" on, read at the next step of a running turn; otherwise the key is absent. Older caches read it as nil, and older builds ignore the key. The
  conversation draws such a message inside the turn that was running instead of as a new turn. When Claude history is
  reread (opening a detached task, importing), the `queued_command` attachment entry in which Claude left that message is
  also read as a message with this mark and placed in the same turn. This applies only to Claude history.
- **Images in sent messages:** user entries in the shared transcript carry the images sent (URL and name). Yardlet's
  read cache and the side chat context JSON store only the file URL and name, not the bytes of inline data URLs. Inline
  images are previewed only from live entries and provider history (Claude rereads the JSONL when a task opens), and
  entries restored from the cache show with the name "Image". The preview is read-only and does not create files or
  fetch remote URLs.
- **Codex mode per task:** the chosen Plan/Default preset is stored as `codex.collaborationMode` JSON in the task's
  provider options. Changing the model, reasoning level or Fast does not clear it. Before resume it is restored to the
  same task's adapter, and when the runtime's list is read, it is matched to the current preset by ID first and by mode
  second; if the runtime renamed a preset, the same mode is looked up in the new list. Tasks without the key, or with a
  key that cannot be read, do not get a mode added. Turning Plan off explicitly or starting to implement a plan stores
  Default. If saving fails, the provider choice goes back to the previous mode. Forks and the pass-through of
  new-conversation options follow the stored value as is. The Codex service tier is an optional field in the same
  selection JSON. The provider ID, account, scope, native history and drafts are not moved or changed.
- **Claude context limit per task:** a limit chosen in the context window (200k, 400k, 600k or 1M) is stored as
  `contextLimit` (tokens) in the task's provider options, and Default removes the key. A task without the key takes
  Settings › General › "Context limit for Claude Code tasks" (`YardletClaudeContextLimit` in Yardlet's preferences),
  read each time its CLI starts and never copied into the task; its shipped value, Claude Code's default, sets nothing.
  Default in the context window names what it stands for now: "Default (600k)" or "Default (Claude Code)". Either limit
  reaches Claude Code only as `CLAUDE_CODE_AUTO_COMPACT_WINDOW` in the environment of that task's process, so no settings
  file changes and other tasks keep their own window. The CLI reads it when it starts, so a task that chooses a limit
  with a runtime gets one back on the same conversation, with no turn: at once when idle, when the turn ends otherwise,
  and at its next start if a background command still keeps it busy. Changing the setting restarts nothing: a task
  without its own limit takes it at its next start. Child tasks, forks and side chats start without the parent's own
  limit and so take the setting's; a conversation `/clear` starts in its place keeps the task's own.
- **Next message suggestions (Settings › General):** only the tasks the person looks at ask for them, as Claude Code's
  terminal suggests only while its window has focus. On screen is what the memory saver counts: the window's task or
  split panes, the side chat it shows, and the tasks the phone shows. On Windows the memory saver itself keeps such a
  task only while its window can be seen; one in a minimized, hidden or covered window goes by its limits. A Claude Code CLI asks in its `initialize` when it
  starts for a task on screen or for the person's own message (a task's composer or a new task, on the Mac or the
  phone); one started for a task off screen (another task's message, a schedule, a continuation, an account move) does
  not. Once that task comes on screen, its CLI starts again on the same conversation with no turn, as for a context
  limit: at once when nothing keeps it busy by the memory saver's rules, otherwise when that settles (its turn's end or
  the memory saver's next look), if the task was on screen within the last three hours. Nothing starts again to turn
  suggestions off: a CLI keeps them until it ends. A CLI that asks is sent `set_prompt_suggestions_paused` when its task
  leaves the screen and again when it comes back; Claude Code 2.1.322 acknowledges it, and goes on suggesting until its
  own feature flag enables the pause. A Codex task asks for a prediction after a turn only while it is on screen or was
  within the last three hours. The setting stays the switch for all of it.
- Per-file drafts in Files are stored in app-owned workspace preferences.
- **A task whose harness did not start:** the task keeps the first message and the startup error in the
  conversation's read cache. Every harness also saves the original draft, including attachments, in the failed
  follow-up queue. The queue item records the ID of the unsent message so the two stay linked across restarts. Retry
  starts the harness and sends the draft. On success, the sent message replaces the unsent copy in the transcript;
  Codex shows the new thread instead. If startup fails again, the message stays visible and queued. Remove takes the
  unsent message out of both the queue and the conversation. A message on its way to a harness is saved beside the queue
  until the harness has it (`OutgoingMessage`). When Yardlet ends first, the next launch puts it back at the head of the
  queue: one that was not handed over yet goes out itself in place of the continuation of the cut-off turn, and one that
  may have arrived is shown as failed and never sent by itself. Claude Code's transcript settles that where it can. Stop
  pressed before the harness has the message holds it back (`TurnStartStopped`): it goes back to the message box or the
  failed queue ("Stopped"), and another task's agent, an automatic fix or a schedule hears that the person stopped
  it (`unstartedByStop`), so that none of them sends it again. The startup error stays visible without Retry, since the
  agent has no request to continue. Messages from another task or a schedule also offer Retry and Remove, with no Edit.
- **Messages that wait** for a settings change, or for a file that is still being added, go on in the order they came: each one
  wakes the next (`WorkUnderWay.Stretch`). Continuations resumed one right after the other can reach the main actor in another order.
- **Why a task lost its runtime, and what ended its turn:** `~/.yardlet/logs/task-coordination.log`, on Windows
  `%LOCALAPPDATA%\Yardlet\logs\task-coordination.log` (one JSON object a
  line, 0600, the newest half kept past 512 KiB) gets a line each time Yardlet takes a runtime off a task
  (`AppModel.detachRuntime`): the time, the task's ID, its harness and the reason (`RuntimeDetachReason`: the task was
  removed, its account changed, a context limit, the memory saver, next-message suggestions for a task back on screen, a
  changed CLI, a sign-in, its stream ended, an edited message). It gets one each time a turn ends too
  (`AppModel.turnEnded`), with what ended it (`TurnEndCause`: the provider's report of the task's state, a provider
  error, the stream ending, a turn that never started, a continuation that had nothing to continue) and the status it
  left. It holds nothing of the conversation, no path, account or
  credential, is written off the main thread, and nothing sends it.

## Runtime paths

The Claude app keeps the Claude Code CLI at `claude-code/<version>/<package-hash>/claude.app/Contents/MacOS/claude`,
and on Windows at `claude-code\<version>\<package-hash>\claude.exe` under `%APPDATA%\Claude`.
Discovery and the relocation of a missing runtime use the same helper (`RuntimeRelocation`) to find, in version order,
the older flat path and completed packages that have a regular `.verified` marker. Incomplete packages, wrong markers and
linked directories are excluded. The helper knows only the layouts of desktop apps that bundle a runtime (the Claude app
for Claude Code, the ChatGPT app for Codex); a user-managed CLI that disappeared is not guessed. When such an app
replaces its runtime while Yardlet runs (the Claude app deletes the previous version when it updates),
`RuntimeSelectionStore.selectedURL` returns the successor path right away, as the next launch would. It looks at the
file each time, so whatever starts a CLI or asks it something uses it; what reads the runtime often on the main thread
(the screens, the remote's snapshot) reads the one last found (`knownURL`), which a new selection, discovery and each
`selectedURL` update, and which is looked at again away from the main thread at most every five seconds while it is read.
The installs offered as choices (`discoveredInstalls`, `automaticURL`) are likewise the ones last found: the search
directories are scanned away from the main thread when the selection changes, when `findNewest` runs (Settings ›
CLI Updates and the remote host settings), and at most every thirty seconds while the list is read.

A task runs on its harness's current runtime each time its runtime starts (`AppModel.runtime(of:)`): the one the person
chose in Settings › Harnesses, or else the newest install found, as the Claude app and the Codex app open every
conversation with the CLI they have now. The path a task recorded is the CLI it last started with and is not run; only
a harness with no runtime at all leaves it, and an attach then names it as missing. Everything that starts a task's
CLI, asks it something or looks up the adapter kept for it uses that rule: an attach, the login check before a move to
another account, a title request, the reads of a detached or archived task (a Codex thread and its limits, a search
result's places, an ACP agent's replay), and archiving or restoring a detached Codex task. Tasks of one harness,
storage scope and account therefore share one adapter, and Codex tasks of one account one App Server, whatever CLI each
recorded. An earlier version Yardlet holds in place of
an update that failed its check (`CLIRuntimeOverrides`) is keyed on the runtime asked for, so every task of the harness
starts it.

Grok Build is looked for first where its installer puts it, `~/.grok/bin/grok` (`%USERPROFILE%\.grok\bin\grok.exe` on
Windows), then at `~/.local/bin/grok` and on the search path. The Cursor CLI became Grok Build, so Cursor Agent is a
legacy entry in the catalog (`HarnessDescriptor.isLegacy`): its saved tasks keep their harness and open, replay and
resume on `cursor-agent` as before, but Settings › Harnesses lists it only while a `cursor-agent` is installed, an
account of it is saved or signed in, or a task uses it (`HarnessCenterListingProjection.isListed`). A person who never
used it sees Grok Build alone, and the new-task screen offers only installed harnesses anyway. A `cursor-agent` that is
a link to the Grok binary (`grok`, or a `grok-<version>` download) is not taken as Cursor Agent's runtime
(`RuntimeSelectionStore.isCompatibleRuntime`), so one install is not shown as two harnesses.

Hermes Agent is a resident personal agent first, so its descriptor's role is `personalAgent`
(`HarnessDescriptor.isPrimaryCodingHarness` is false). New tasks, suggested tasks, schedules and the remote's new
task offer only coding harnesses (`RuntimeSelectionStore.newTaskDescriptors`), and a new-task draft that still names
Hermes falls back to the first of them. Saved Hermes tasks keep their harness and open, replay, resume and retry
on `hermes acp` as before, a schedule that already runs on Hermes keeps it, and Settings › Harnesses lists Hermes
while it is installed, an account of it is saved or signed in, or a task uses it.

When the runtime changes, a task already attached keeps the process it has, and its next start uses the new runtime; no
turn is cut off. When the person chooses another runtime in Settings (Harnesses or CLI Updates, also from a remote
window), and when a CLI update, made by Yardlet or found by its check, passes or is returned to an earlier version, each
idle attached task of that harness also ends its runtime at once (`AppModel.harnessRuntimeChanged`); a task in a turn,
or with work its runtime holds, keeps its process until that work settles and then ends it at the memory saver's next
look, whether or not the memory saver is on, so a process of the replaced CLI does not outlive its last task's work.
An ACP agent that does not advertise `loadSession` keeps its tasks on the process they have, since it could not load
them again.
Another install that discovery finds newer is used from each task's next start. The task's row is
pointed at the CLI it starts with before the task attaches, before a move to another account asks that CLI whether the
target account is signed in, before a title is asked of it, and before a fork, an edit or a file restore attaches it
(`AppModel.sessionWithCurrentRuntime`), but not while it is attached; restoring the index and the reads write nothing.
Only the executable changes: the provider ID, storage scope, account binding and native history stay, no credentials are
copied and there is no sign-in. Choosing an older runtime opens conversations a newer version wrote; neither provider
documents that this works, and Yardlet does not check it.

## Opening a saved task

**Claude Code.** On selection or status refresh, and before resume, Yardlet reads the native main chain of a detached
Claude task with the stored provider ID, account/home, scope, runtime and workspace. It reads the newest part of the
file first and earlier parts as the person asks for them ("Reading long histories in parts" below, which also gives the
limits). A late result is not applied if the task is attached or running, or if its identity or cache changed. Entries
use stable native UUIDs, and the reading anchor moves only on a unique content match. Drafts and native files are
preserved, and on failure the cache and ID stay. There is no automatic import, session move or model input, and no copy
of credentials or homes.

The file knows nothing of an ending that only Yardlet saw: the CLI ended in the middle of a turn, or a CLI that did not
answer a Stop was ended. The read therefore keeps the mark of the stop, and while the task stands as failed the error
that ends the shown conversation, together with the message of that turn when the CLI never saved it
(`SavedConversationEnding`). Such a message counts as unsent below an error, so Retry sends the message itself. Unsent
messages right before it stay with their errors. A message is missing from the file only when what was read ends before
it was sent; the same words count as that message unless an earlier message of the page already is the saved one. The
read adds nothing when the file tells the ending itself or holds a newer message, and what it kept goes with the next
read after a turn that went well. Antigravity's log is read the same way.

Claude Code creates a conversation's JSONL file only when a turn is written, not on `initialize`, and never creates one
for a temporary (`--no-session-persistence`) session. When a detached Claude task with a stored provider ID attaches again
without a native fork source:

- A temporary session starts with `--session-id` and `--no-session-persistence` rather than `--resume`.
- A task with no prior persisted conversation (no assistant, reasoning, activity, permission, plan or compaction entries
  in its transcript, no provider title, no completed turn and no idle compactions) checks whether `<id>.jsonl` exists in
  the task's Claude `projects` folder (`ClaudeSubagentTranscriptReader.transcriptFileState`). Only when the file is
  positively absent does Yardlet prepare `--session-id` with that same ID; any existing file, link, FIFO or unreadable
  scan keeps `--resume`.
- If `--resume` still exits with `No conversation found with session ID` (or `startup_failure_reason`
  `resume_target_not_found`, as when an aborted first turn left an empty file), `ClaudeAdapter` reports
  `ClaudeSessionNotFound`. A task with no prior persisted conversation (and no `nativeConversationOrigin` edit binding)
  recovers by starting a fresh Claude session; a task that previously had a conversation keeps its transcript and draft
  and shows the error instead of starting a blank session.

A conversation Claude Code ran in its experimental Code Mode (`CLAUDE_CODE_EXPERIMENTAL_CODE_MODE`) reads the same way.
Each script is a `REPL` call, which reads as its code. Each call the script made follows it as a record of its own,
which CLI 2.1.327 saves with an empty result and with what the call returned in its typed result (`toolUseResult`);
the call's line shows that. Claude Code turns Code Mode on only in its own interactive terminal, so a session Yardlet
starts never runs in it, and resuming a Code Mode conversation in Yardlet fails with the CLI's own words, which give
the terminal command that resumes it.

**Codex.** Opening a detached Codex task reads the saved thread through that task's App Server (same account and storage
scope) with `thread/read`, so commands and file changes show too (YHP `yardlet.codex.thread.read`). It reads only the
metadata (`includeTurns: false`) and one page of the newest turns, and reads earlier pages on scroll ("Reading long
histories in parts" below). It does not send `thread/resume` or `turn/start`, and does not change the account, home or
authentication. The read cache stays as the first view, and the thread read replaces it in the same conversation view
(the reading position carries over through the name-based IDs above). The read itself saves nothing; when the app
quits, the read cache is rewritten from that view, as for any other visible Codex thread. A failure or a response
without turns leaves the cache as it is.

**Other ACP agents (OpenCode, Kimi Code, Grok Build, Hermes Agent, Kiro CLI).** A detached task that shows nothing, an imported or
unarchived one, shows the conversation the agent replays when the session loads (`ACPSessionHistory`,
`AppModel.replayACPConversation`). Yardlet starts the agent's ACP process for the read alone, with the task's runtime
and the arguments and account folder environment the task's own process gets, sends `initialize` and `session/load`
(the stored provider session ID, the task's folder, no MCP servers) and stops the process once the load answers. The
replayed messages, thinking, tool calls and plan become the conversation through the same projection as a running
turn (`ACPReplayTranscript`), and the read cache keeps them. There is no `session/new` or `session/prompt`, and the
account, folder and sign-in stay as they are; the agent starts what it starts for any session it loads, such as its own
MCP servers, and they end with the process. A conversation is replayed once a launch, whether or not it brought
anything, and only while the task shows nothing, so a task with a read cache keeps it. Opening the task starts the
read; resting the pointer on its row does not. Attaching waits for a replay in flight, so the read's process has ended
before the task's own process loads the same session, and what the person sent meanwhile stays after the replayed
conversation. When the task's own process loads the session, what the agent replays before the next prompt is not
shown again (`ACPAdapter`). A failure leaves the task, its binding and the agent's record as they are.

## Editing, forking and restoring files

**Editing the latest input.** `TaskDraftSnapshot.editState` is optional JSON that stores together the original provider
ID, account, scope and workspace, the user/assistant boundary, the unsent draft and attachments from before the edit,
plus a bounded read cache. Existing draft JSON is read as is and the index schema does not change. Opening or cancelling
an edit does not write provider history. Before sending, Yardlet checks again that the original is the same and idle.

- Codex reads the retained history after a native revert or legacy rollback on the same ID, then sends the input. A
  runtime that does not support legacy rollback answers with an unsupported-method response, which is handled as that
  exact failure, and the draft and original are preserved. Other errors are not turned into "unsupported", and the
  native format is not migrated automatically.
- Claude first stores the planned new UUID in the draft, then switches the same local record's provider ID and the
  existing `inherited_context.nativeForkSource` together. A prepared switch stays fixed across restarts and retries, and
  the earlier native JSONL is not modified or copied to another home. There is no cancel after sending that goes back to
  the original ID. Late events from a retired handle cannot overwrite the new ID.

**Editing the first message.** The first message has no fork assistant boundary, so the origin below is kept but not
injected as text context. `HarnessNewSessionConfiguring` explicitly prepares a new `--session-id` launch with the same
native ID only when the stored planned ID does not exist yet. If a stored child exists, it resumes with its own ID, and a
damaged or replaced file is not swapped for an empty conversation. Ordinary resume does not use this new-session path.

**Retry on a failed turn.** Codex retries capacity and connection errors with an empty continuation and the corresponding
native trigger. Other retryable failures in Codex and transcript-based tasks send `Try again` in every app language.
When the program of an ACP agent or of Pi ends and nothing at all came back since the message, that agent may never have
kept it: the message counts as unsent and Retry sends it itself (`TranscriptRecoveryProjection.unansweredRequest`).
A first message saved after its task failed to start is retried from the failed follow-up queue instead, as described
above.
The original provider ID, scope, account, draft and retained history stay, and Yardlet checks the latest turn to reject
duplicate or late actions.

**Editing Claude messages with native images.** Only text and base64 images from the active chain are restored into the
shared draft. The original image's MIME type and decoded bytes are stored as an immutable data URL and passed over YHP as
an `inline_data` block. They are not turned into local files, and remote URLs are not read.
`ConversationEditState.originalInputFingerprint` is an optional digest that stays compatible with existing JSON, and
checks right before sending whether the original user content changed. The attachment preflight comes before the
provider ID/history switch. Cancel restores the original unsent text and attachments. Editing does not copy or move
provider history, homes or credentials. At most 8 base64 images, each at most 8 MiB decoded, are restored within the
scoped JSONL read limit, and documents, unknown types and non-base64 images are not restored as edit input.

**Opening the original of an edited conversation.** When a Claude message is edited, the optional JSON in
`inherited_context.nativeConversationOrigin` stores the original provider ID, harness, account/home, scope, workspace,
runtime, options and project/additional roots together. It stays compatible with the existing context/draft JSON and the
SQLite schema. Opening the original reads that binding's main chain with a bounded read and links the original ID to a
separate local record. It also reads the last unanswered user input, and does not reuse a record because the same ID
exists in another home or scope. The current chat, draft, reading position, ID and native files are preserved, and there
is no provider attach, model send or authentication change. An open record with the same binding is reused as is. Old
context without native metadata is not linked to the current account by guesswork.

**Claude file checkpointing** is turned on with the provider process's native environment flag. No new checkpoints are
created and inserted into history already saved. Restoring files is a `rewind_files` dry run on the original user UUID
followed by an explicit separate run, and does not switch the conversation. For changed files, only regular files in the
stored workspace or additional roots are read, their fingerprint is fixed at review, and it is checked again before the
run. Symlinks, FIFOs, files outside the scope and review results that changed are rejected. When Claude Code answers the
run with an error, the run is over and the conversation goes on; only a run that was never answered, or that Claude Code
calls unfinished, holds back messages and further restores until the program ends.

**Native fork and reset.** Forking from a chosen Codex turn sends the original ID together with `lastTurnId` and creates
a separate local record with a new provider thread ID. The source's history is not rolled back or reverted. A Claude fork
uses the same account, scope and workspace as the parent and fixes the original assistant UUID: Claude's last text that
calls no tool. A parent still running or waiting for approval forks too, as in the Claude app, through the steps it
finished; the call in progress is left out, since the CLI resumes a fork through that point as it stands. The CLI forks
a conversation another process holds (`--fork-session`). The new UUID and the
original ID and point are stored together in the optional `nativeForkSource` of the `inherited_context` JSON. With a CLI
that does not create the child file before the first input, a restart still prepares the native fork at the same
boundary, and if the child's native file is stored, it resumes with that ID. If preparing the native fork fails, it does
not fall back to a text snapshot. File lookup uses the existing scoped read boundary, and native files are not written
directly or moved to another home. The existing context JSON and DB schema stay compatible, and older snapshot side
chats are not converted automatically. An ACP agent whose `initialize` advertises `sessionCapabilities.fork` (Antigravity
CLI from 1.5.23) forks its whole session with `session/fork`, which takes no point inside it: Fork task and the side
chat create the local record and start its runtime at once, and that runtime sends `session/fork` with the parent's ID
in place of `session/new`, so the fork holds the conversation as it was when it was made, under the account, scope and
workspace of the parent. The new session ID the agent answers is the record's from then on; a later start loads it,
and the parent's history is not touched. Fork from here stays Claude's and Codex's, since `session/fork` has no turn to
fork through. Whether an agent forks is learned from its process's `initialize`, so a task offers it once one of that
runtime's processes has answered, and goes on offering it after those processes end, until another CLI becomes the
harness's runtime. A task with no saved session yet has nothing to fork. An agent that does not advertise it offers no
fork, and its side chat starts from the reading snapshot. A fork the agent refuses leaves no task behind and starts no
empty session in its place. Reset creates an empty local record with the same project, account and scope. The
existing ID, history, draft and read state are preserved, and that native session is not cleared. The project/additional
roots and stored options are kept as well.

**Side chats.** A side chat is temporary, as the Codex app's side chat; Fork task is how a conversation is kept as a
task. The index never holds a side chat's row (`SessionStore.isTemporary`), Yardlet writes no reading snapshot of its
conversation, and the task's link to it (`TaskWorkspaceState.sideChatSessionID`) lasts for this launch only. The harness
keeps none of it where it can (`HarnessHistoryFreeSessionConfiguring`): a Codex side chat forks the thread with
`ephemeral: true`, a Claude Code side chat runs its fork (`--resume … --fork-session --resume-session-at`) with
`--no-session-persistence`, and a Pi side chat runs with `--no-session`. An ACP agent that advertises `session/fork`
forks the parent's session for the side chat, which its own history keeps. Other harnesses (other ACP agents) start a
session of their own with the side chat's context, which their own history may keep. Closing the side chat's
tab, deleting or archiving its task, or quitting Yardlet ends it: its runtime closes and its draft, panels and
conversation go as a deleted task's do, so nothing of it is there after a restart. While it is open its runtime is kept,
since nothing else holds its conversation. A side chat made before side chats were temporary is a task in the index and
stays one; a saved `sideChatSessionID` key is ignored and dropped on the task's next save.

## Reading subagent conversations

With the provider session ID, account binding and scope stored on the parent task, Yardlet reads only the native
subagent logs in that Claude config. Task IDs, agent IDs and tool-use IDs are kept as optional UI metadata and do not
become new provider session IDs. Reading involves no native session resume, task creation, model turn, change of the
parent's selection or history write. The current record's storage scope is also checked before and after reading the
file. Subagent conversations are read-only, and this does not mean that direct input to a separate child session is
supported.

## Provider titles

Title refresh rereads the provider titles of tasks whose harness stores one (Grok Build, Claude Code, OpenCode, Kimi Code
and Antigravity CLI; `ProviderTitleSource.pull`, `ProviderSessionTitleResolver`) at app launch, on task selection and
when the app becomes active again. OpenCode's title comes from `opencode.db`, from `session_v2` (2.4, where new sessions
live) and otherwise from the older `session` table. It reads only native metadata the resolver supports, and when the provider is
detached it does not resume the task or send a message. Codex is not read this way: the attached session announces the
thread's `name` in its presentation (`ProviderTitleSource.push`), and a detached Codex task is not woken to ask. Both
sources use the same rules for applying a title.

- Manual names and old names of unclear origin are kept. Only provider/automatic/provisional titles and legacy records
  whose title is exactly the first prompt are candidates.
- Applying a title does not change `updatedAt`, and repeated SQL writes of the same title are skipped. Pins, read state,
  provider options, drafts, selection and recent-activity order are preserved.
- The per-session read token and the latest record's ID/scope/title/origin are checked again. A late response does not
  overwrite the result of a newer read, a manual name, a deletion, a cancel or a shutdown.
- Attaching a task, the start and ready status reports the runtime sends on attach (when no turn was in progress), and
  saving settings such as model, reasoning and mode do not change `updatedAt` either. Recent activity is sending, a turn
  in progress, waiting for approval, completion, failure and renaming.
- A rename by the person keeps the replaced name in the index (`previous_titles`, the last five, newest last), and the
  sidebar and archived-task searches still find the task by it. A provider's next title replaces its last without
  keeping it.

When no provider title has arrived about ten seconds into the first turn, the task takes a local fallback title made
from its first request without a model call (`SessionTitleProjection.fallbackTitle`, origin `automatic`), and a
provider title that arrives later still replaces it. Claude Code names a session only when its first request is at least
ten characters long, so a task opened with a shorter request keeps the fallback, as Claude Code's own session list shows
such a session by its first prompt.

- **Folder name:** a request the fallback cannot shorten is prefixed with its folder's name (`<folder> · <request>`), and a
  row under its project leaves the project's name out (`titleUnderProject`). A chat's folder (`ChatWorkspaces`) is a
  generated name such as `new-chat-4`, so a chat's fallback is the request alone.
- **Stored titles:** a chat title an earlier version stored with its folder's name, with origin `automatic` or
  `provisional` only, is read from the index without it (`SessionTitleProjection.storedTitle`), so the sidebar, the
  window title, the task tools and the remote windows show it the same way. The index keeps the old text until the
  task's row is next written. A provider's title, the person's name and a name from **Rename from Recent Conversation**
  are never changed.

A task that moved to another harness keeps its name: the titles its new harness gives are left alone unless the task has
only a provisional one or the one Yardlet made from its first message, and a new Codex thread gets the task's name without a naming turn, so the handed
record is never sent a second time to find a name for it (`AppModel.harnessSwitchTitle`, `CodexThreadTitle`).

A provider title is given once, from the first request (Claude Code writes its `ai-title` in the first turn; Yardlet
names a new Codex thread the way the Codex app does, `CodexThreadTitle`), so a long task's name stops saying what it is
about. **Rename from Recent Conversation**, in the row's menu and the task title's menu beside Rename, names it again
on request (`RecentConversationTitle`). It is offered for Claude Code and Codex; other harnesses have no
non-interactive way to run their small model without the person's tools, and the item is left out for them.

- **Input:** the person's messages and the start of the closing answers of the latest four turns with words, about
  3,000 characters at most, read the way opening the task reads its saved conversation. The prompt keeps the
  first-request rules: plain text in the conversation's language, at most 36 characters and about five words.
- **Side call:** on the task's own account, in an empty temporary folder that is removed afterwards. Before asking
  for a title, Yardlet checks the plan limits for the task and the title model. An exhausted window stops the
  request and leaves the name intact. Claude Code runs
  `claude -p` once with the newest Haiku in the account's model list (the `haiku` alias, which the CLI resolves, unless
  a newer Haiku is listed by its full ID), `--safe-mode` (no CLAUDE.md, skills, plugins, hooks or MCP servers),
  `--tools ""`, `--strict-mcp-config`, `--disable-slash-commands`, `--no-session-persistence`, a one-line
  `--system-prompt` and `MAX_THINKING_TOKENS=0`; the conversation goes in on standard input. `--bare` is not used
  because it signs in only with an API key. Codex runs one turn of the newest luna model in the account's `model/list`
  (the App Server's default model when none is listed) on an ephemeral, read-only side thread of the account's App
  Server, attached or not, with a one-line `baseInstructions`, the features the first-request side thread leaves out,
  no skills list, memories, or permission, app and environment context, and each MCP server that `config/read`
  reports turned off by name (an empty `mcp_servers` table would leave them on). Codex still sends the account's own
  AGENTS.md and its built-in tools there, as on its first-request title thread; no setting leaves them out. Neither
  call is written to the task's history, and no turn starts in the task.
- **Result:** applied through Rename, so the title becomes the person's (`manual`), an attached Codex thread gets the
  name with `thread/name/set`, a running Claude Code session with `rename_session` (below), and the previous name stays
  searchable. The row shows a spinner while the call runs.
  A failure, or a task with no conversation yet, leaves the name as it was and says why; a name the person gives the
  task meanwhile is kept.

Claude Code's other sessions list and message a task by the name its CLI registers (`ListAgents`, `SendMessage`). Each
start and resume passes the task's title of the moment, on one line, as `CLAUDE_CODE_SESSION_NAME` in the environment
of that task's process, the variable Claude Code names its own background sessions with (`ClaudeLaunchOption.sessionName`).
Unlike `--name`, it writes nothing into the conversation: no `custom-title`, which the Claude app, `/resume` and the
title refresh above read as a name the person gave, and no `agent-name`. A name the person gave the session in the
Claude app stays in its file as it was. A task without a title keeps the CLI's own name, made from its folder.

- **The person's rename:** Rename, **Rename from Recent Conversation** and a rename from the phone also reach a running
  CLI, after Yardlet's own rename (`HarnessRunningSessionRenaming`), as the stream-json `rename_session` request with
  `source` `host`, the way an IDE hosting Claude Code renames a session, and the session's ID, so the CLI refuses it for
  any other conversation. No turn starts. The other sessions see the new name at once, and the CLI keeps it as the
  person's own (`custom-title`), which the Claude app and `/resume` show and the title refresh reads back unchanged. A
  CLI that refuses or does not answer leaves Yardlet's rename as it is.
- **Automatic titles and detached tasks:** the CLI has no request that changes the name alone, so a title Claude Code
  or Yardlet makes, and a rename while the task has no CLI, reach the other sessions at the task's next start and are
  not written into the conversation; until then the other sessions see the title it started with.

## Archive and unarchive

Archiving can be undone. **Archived tasks** at the bottom of the sidebar (also in the Task menu and the command palette)
shows the archived tasks in place of the task list, most recently archived first, searches them by title, project and
harness, opens one's conversation read-only, and restores them with **Unarchive**.

- **Index:** the `archived` column is 0 (listed), 1 (archived) or 2 (deleted, or created and then discarded by a failed
  fork or import, or a side chat from before side chats were temporary). Archiving writes `archived_at` and `provider_archived` together. Rows written before these
  two columns existed have no date and read as `provider_archived = 0`, and rows deleted or discarded at that time are
  also 1, so they show among the archived tasks too (there is no record to tell them apart).
- **Unarchive:** sets the same row back to `archived = 0`. The provider session ID, storage scope, account binding,
  project, additional roots, pin and title stay as they are. A task archived while running comes back in the ready
  state, as when restored after a relaunch. If the task's project was hidden, it becomes visible again. It does not open
  or attach the task and does not start a model turn.
- **What archiving means:** Yardlet follows each harness's own meaning of archive. In Codex, archive is a property of the
  thread that the Codex app, the CLI and the App Server share, so Yardlet's archive and unarchive always reach the
  thread. In Claude Code, archive is only the Claude app's list state (the CLI has no archive), so Yardlet's archive
  stays in Yardlet's list, and Yardlet only follows an archive the Claude app made first ("Following the session list").
- **Codex native thread:** archiving a Codex task sends `thread/archive` (`threadId`) whether or not the task is
  attached, then archives the index row with `provider_archived = 1` (`AppModel.providerSessionLifecycle`). An attached
  task's request goes to the App Server its runtime is attached to. A detached task's goes to the App Server of its
  account and storage scope that reads a detached or archived thread, after the account binding and runtime checks that
  restoring makes. Codex archives a thread that no App Server has loaded (codex-cli 0.172.0), and that App Server needs
  no sign-in for it. Unarchive sends `thread/unarchive` (`threadId`) the same way when `provider_archived = 1`, then
  restores the index. There is no `thread/resume` or `turn/start`.
  - **Failures:** when the thread cannot be reached (the CLI is missing or does not start, or the App Server answers
    with an error), the task stays where it was, listed or archived, the error is shown, and the action can be tried
    again. This is how archiving an attached task already failed. When Codex answers that the thread is not in the
    list the action moves it out of, the action goes on in Yardlet: `thread/archive` answers "no rollout found for
    thread id" for a thread already archived (in the Codex app, say) or gone, and `thread/unarchive` answers "no
    archived rollout found for thread id" for one unarchived elsewhere or gone (0.172.0). A task with no thread yet,
    or whose account folder is gone, is archived and restored in Yardlet alone (`provider_archived = 0`).
  - **Following the source's archive:** a task archived because the Codex app or the Claude app archived it records
    `provider_archived = 1` as well, since the source has it archived ("Following the session list"). Restoring a
    Codex one unarchives its thread as above. A Claude one is restored in Yardlet alone: its adapter keeps no sessions
    of its own, and the Claude app's list is not written.
  - **Existing rows:** tasks archived while detached before archiving reached the thread, tasks archived by following
    the source before it was recorded, and rows from before the column existed have `provider_archived = 0`. They stay
    as they are: restoring them leaves the thread alone, and nothing moves them to Codex's archive.
  - Native-side archive, unarchive, delete and rename go only to adapters that implement
    `HarnessSessionLifecycleProviding` (Codex and its YHP wrapper, whose `yardlet.codex.thread.archive` and
    `yardlet.codex.thread.unarchive` name the thread by `providerSessionID`). Delete and rename reach the thread only
    while the task is attached. The Claude Code CLI takes no archive or delete request; only the person's rename
    reaches its running session ("Provider titles").
- **Reading an archived task:** choosing a row shows the task's conversation in the window's task area, as the Codex
  app previews an archived chat and the Claude app opens an archived session, with the archived note and **Unarchive**
  in the composer's place (`ArchivedTaskConversation`). It is read as opening a detached task reads it, with the stored
  provider session ID, account, storage scope and runtime (a runtime its desktop app moved is read where it lives now,
  without writing that to the row): the newest part of the Claude JSONL and then earlier parts as the person scrolls
  up, Codex's `thread/read` and `thread/turns/list` pages through the App Server of that account and scope (codex-cli
  0.166.0 answers both for a thread in `archived_sessions`, without `thread/unarchive`), Antigravity CLI's log, or the
  session another ACP agent replays on `session/load` ("Opening a saved task" and "Reading long histories in parts"
  above). What is read lives only in the window's `ArchivedTaskReading`: no read cache, Codex state, reading position,
  draft or index row is written, nothing resumes, attaches or starts a turn, and the task stays archived. Back, another
  task or Unarchive let it go. Unarchive there restores the task as above and the window shows it with its composer.
  Harnesses whose saved conversations Yardlet does not read (Muse Code, Cursor Agent, Pi) and a history that cannot be
  read (the file, runtime or account is gone) say so in place of the conversation.
- **Local caches:** archiving deletes the draft, the conversation cache and the Codex timeline cache. An unarchived
  Claude task rereads its native history when opened, and a Codex task reads its native thread with `thread/read` when
  opened and loads the conversation from the native thread on continue (`thread/resume`) or the next send. An
  unarchived task of another ACP agent shows the conversation the agent replays when it opens ("Opening a saved task"
  above).

## Importing conversations from other apps

Import adds only what the person chose, one index row each. It does not copy or move native history, authentication or
homes, and stores the provider session ID, the `.native` scope and the account binding together.

- **Import does not start a runtime:** an imported task is created detached, like a task restored after a relaunch (no
  `attach`). It attaches on the first send. When opened, Claude rereads the native JSONL, Codex reads the thread with
  `thread/read` and another ACP agent replays the session with `session/load` ("Opening a saved task" above). For a
  Codex task imported from a search result, the match positions are asked only with `thread/searchOccurrences` on the
  App Server of the same account and scope. A conversation already imported (same harness, scope, provider ID and
  account, or for Claude an account that shares the history) opens the existing task.
- **ACP agents in Import conversation… (the File menu and the account menu; on Windows the account menu, New task and
  the command palette):** besides Claude Code, Codex and Antigravity CLI, the sheet lists each other ACP agent that is installed
  (OpenCode, Kimi Code, Grok Build, Hermes Agent, Kiro CLI; `ACPSessionHistory.reads`). The list is the agent's own `session/list`
  (`cwd` the chosen project folder's real path, as `getcwd` gives it to a CLI started there and as the CLI saves its
  sessions: `/private/tmp/…` for `/tmp/…`, links resolved, no trailing slash, on Windows `C:\Users\me\proj` rather than
  a file URL's `/C:/Users/me/proj/`, since an agent such as OpenCode matches the folder character for character; and
  `cursor` for the next page), read by a process of the read's own that stops after `initialize` and the list, with no
  session made or loaded. The agent must advertise `sessionCapabilities.list`, or the sheet says it does not list its
  conversations; a signed-out Kiro CLI advertises neither listing nor loading, so it asks for the sign-in instead. Only sessions whose `cwd` is that folder show, since an agent may list every folder's; each one's title
  is the agent's `title` (its first line) and its time `updatedAt`. The account is the one chosen in the sheet: a saved
  Kimi Code, Grok Build, Hermes or OpenCode account's folder (`KIMI_CODE_HOME`, `GROK_HOME`, `HERMES_HOME`, OpenCode's
  XDG folders) is the environment the list is read in, and the imported task keeps that account's binding with the
  agent's session ID and the `.native` scope. Codex's search is not offered; nothing is copied into Yardlet's folders.
- **Bulk import (File > Import Conversations from Other Apps…; on Windows the account menu, New task and the command
  palette, `WinUI/OtherAppImportPane.swift`):**
  - The Claude source is the Claude app's
    `~/Library/Application Support/Claude/claude-code-sessions/<org>/<account>/local_*.json` (on Windows
    `%APPDATA%\Claude` or the same folder inside the app's package, whichever changed last apart from
    `claude_desktop_config.json`, which other programs write too, `OtherAppFolders`). These are undocumented
    files the Claude app owns, so they are only read (4 MiB per file, at most 2,000 files, links excluded), and a
    missing key or a value of another type counts only as that value being absent. Only sessions that are not archived
    and whose `cliSessionId` history is in the chosen Claude account's `projects/<folder name>/<id>.jsonl` show. The
    provider session ID is `cliSessionId`, and the account is the one chosen in the sheet (by default the new-task
    account).
  - The Codex source is `thread/list` on the App Server of the default Codex sign-in (`~/.codex`). It asks with no
    folder, `archived: false` and `sourceKinds: ["cli", "vscode", "appServer"]` (YHP
    `yardlet.codex.history.interactive`), and also drops from the response threads whose `source` is `exec` or
    `subAgent`, threads that have a `parentThreadId` and `ephemeral` threads. Codex app threads have the `vscode` source
    (codex-cli 0.157.1). The account is the default Codex sign-in (no binding).
  - Placement is decided in one place, `ConversationImportPlacement`: a conversation joins a shown project whose root is
    its folder, its worktree's origin (a Claude app worktree, `cwd` inside `originCwd`, or a linked Git worktree) or a
    folder it is inside. An unregistered real folder (or its worktree's repository root) is registered as a project on
    import and grouped under its folder name in the import preview. Chat folders (`ChatWorkspaces.isChat`) never create
    a project and come in under Chats. A folder of a hidden project keeps its conversation in Chats too
    (`moved_to_chats` 1), and the project stays hidden without creating a duplicate project. The task folder is always
    the conversation's `cwd`, and the worktree's origin, name and branch go into the existing `origin_workspace_path`,
    `worktree_name` and `branch` columns. The folder's Git records come first, and if the folder does not exist, the
    session file's values are used.
  - Values carried over: the title (`titleOrigin` provider), Claude's model, effort and permissionMode
    (`ClaudeLaunchOption` keys, `default` becomes `manual`, others stay as they are), and the Claude app's
    `additionalDirectories`, which join the task's `additional_roots` after its project's other roots. Codex values are not carried over
    because the thread holds the model. The task's recent activity is the other app's last activity.
  - The folder-to-project conversion of the folder settings from before projects runs once
    (`didImportFolderPreferences` in `~/.yardlet/projects.json`), so a relaunch does not retroactively promote existing
    tasks already in Chats into projects.
- **Claude conversations held by another app:** the Claude app keeps the CLI process of an open session alive, and one
  process streams only to its own client. Two processes must not both continue one conversation, so if a live process of
  another app holds that session ID in the chosen account's `sessions/<pid>.json` (child and grandchild processes
  Yardlet started are excluded), Yardlet refuses attach, send and `resume`, and shows "This conversation is still open
  in the Claude app. It continues here once you close it there." on the task. The draft stays and the task state does
  not change. Import itself is not blocked. Once that process ends, sending attaches as usual. A registration whose
  process started at another time than its `procStart` says belongs to a process that has gone and holds nothing.
- **Processes a Yardlet that has gone left behind:** the CLI keeps running after its standard input closes while a tool
  call or a background command runs, so when Yardlet crashes or is killed, such a process is adopted by launchd and
  stays registered with Yardlet's entrypoint (`native-harness-client`). Nothing reads it any more, so it is not taken
  for another app: before Yardlet continues that conversation, it sends the process SIGTERM (the CLI then ends its own
  commands and removes its registration) and ends what is still running a few seconds later. A process whose parent is
  alive, such as one a development build of Yardlet runs at the same time, is not touched and still holds its
  conversation. Windows ends such a process with Yardlet itself (a job object), so nothing is left there to end.
- **Read-only following:** while a detached Claude or Codex task is visible, Yardlet checks the size and modification
  time of the native file (the Claude JSONL, or for Codex the rollout `path` the last `thread/read` reported) every 2
  seconds, and if they changed, reads it again with the same guards as the open path. Only the newest part is reread
  ("Reading long histories in parts" below). It saves, sends and resumes nothing. It stops when the task attaches or is
  no longer visible.
- **Codex boundary:** there is no registry that tells which threads another App Server has open, so Codex has no send
  guard. Sending from Yardlet to a thread the Codex app is still running can make two App Servers continue the same
  rollout, and coordinating this is the provider's job.

## Reading long histories in parts

Opening a detached task does not read the whole history first. It reads and shows only the newest part, and reads more
of the earlier part when the person scrolls to the top of the conversation or presses ▲ on the rail. Following what
another app writes also rereads only the newest part. Every read uses the provider ID, account and storage scope stored
on the task, saves, sends, resumes and attaches nothing, and does not change native history, authentication or homes.

The open read starts the moment the task is selected, and when the pointer rests on a sidebar row for 120 ms, a detached
task not yet read in this run is read ahead (`AppModel.readSavedConversation`, `prefetchSavedConversation`). What is
read, the scope and the account are the same, and the only thing written is Yardlet's read cache. A conversation with
nothing to show while it is read shows as loading instead of "Start a conversation".

- **Codex (detached tasks):**
  - On open: through that task's App Server (the registry adapter, same account and scope) it reads `thread/read`
    (`includeTurns: false`, metadata and the rollout `path`) and only the newest turns with `thread/turns/list`
    (`sortDirection: "desc"`, `itemsView: "full"`, `limit` 5 = `CodexThreadPaging.newestTurns`). The response has `data`
    (newest first), `nextCursor` (before it, that is, earlier turns) and `backwardsCursor` (after it), and codex-cli
    0.157.1 answers even for threads that are not loaded. `nextCursor` goes into the existing `turnsNextCursor`, and in
    the conversation it is `ConversationEarlierTurns.provider(cursor:)`.
  - Earlier pages: `loadMoreCodexTurns` does not attach a detached task. It reads `thread/turns/list` (that cursor,
    `limit` 10 = `CodexThreadPaging.earlierTurns`) through the same App Server and puts the result in front. A page that
    arrives after the task attached or the cursor changed is dropped. Attached tasks use the adapter's `loadTurns`, with
    the same 10 turns a page.
  - Following and reopening: for a thread already shown, only the first page of `thread/turns/list` is reread and merged
    (`CodexTaskReducer.mergeNewestTurnPage`). Turns in the page replace the ones held, and turns after the page's oldest
    turn that are not in the page (reverted turns) are removed. Turns read before that and the cursor stay. If no turn
    overlaps (more than a page of turns piled up), it starts over from that page.
  - YHP: the optional field `newestTurns` of `yardlet.codex.thread.read` (`HarnessProtocolCodexThreadReadParams`).
    Without it, the whole thread is read (older peers). The method `yardlet.codex.thread.turns.read`
    (`HarnessProtocolCodexThreadTurnsReadParams`: `threadID`, `cursor`, `limit` → `HarnessProtocolCodexTurnPage`, turns
    oldest first). Neither creates or registers a session.
  - The read cache (`[TranscriptEntry]`, at most 500 entries) is rewritten from the visible thread, so it holds only the
    turns loaded.
- **Claude (detached and attached tasks):** reading further back has no overall size cap and can reach the start of the
  file.
  - Read budget `ClaudeTranscriptTail`: first the last 1 MiB of the file (`readNewest`). Each time earlier turns are
    wanted it doubles (2, 4 and 8 MiB), and after that it grows by 8 MiB (`stepBytes`: 16, 24, 32 …) up to the start of
    the file. The budget counts from the end of the file at the time of the first read. The budget and the range read
    live only in memory, per task and provider ID (a different conversation ID starts over). Nothing is saved.
  - Going back to the newest part: with the memory saver on, a task without a runtime that was read further back than
    8 MiB and that nobody has seen for three hours (no window, side chat, phone or paired computer) is read again as on
    open, and earlier turns are offered again. Nothing changes when the place left in it lies in the part that would go.
  - Window (`ClaudeTranscriptWindow`): an index of the lines read (record ID → line offset, length, parent,
    `logicalParentUuid`, kind, meta, sidechain and tool call/result IDs, with no body), the request record of the first
    visible turn and its entry (the boundary), plus whether the chain continues earlier (`hasEarlierRecords`). It also
    keeps the file's device and inode and the size at the first read, so it reads no further in a changed file (another
    inode, a smaller size).
  - Reading further back (`readEarlier`, `readEarlierTurns`): reads and parses only the bytes before the window and adds
    them to the index (for the same ID, the line later in the file wins). The chain continues from the boundary record's
    parent into the newly covered part, and its projection is put before the visible entries. The first turn the read
    cuts into (the part before its request) is left out, and if the read has not reached any turn's request yet (a turn
    longer than one step), nothing is inserted and it reads further. Records before the boundary that were already
    covered (a turn left out earlier) are read again from the file through the offsets in the index. Several steps
    within one request carry the parsed values forward, so the same bytes are not parsed twice. Entry IDs are built from
    the history's uuid and order (`session|uuid|ordinal`), so reading in parts gives the same result as reading the same
    budget at once.
  - If the last turn is longer than the first read, only part of that turn shows (without its request)
    (`partialRecord`/`partialEntry`). Reading further back projects the whole turn again from its request and puts it in
    place of that part (`ClaudeTranscriptRead.replacesThrough`, `TranscriptBuilder.replaceEntries(through:)`).
  - If the first read (`readNewest`) starts inside an earlier turn, the tail of that turn (its last step and final
    answer) is not left out but shows above the first request (`partialEntry` is the last entry of that part, and the
    boundary is the first request), so a final answer just after the window boundary still shows on screen and in
    `read_task`. Reading further back puts the whole turn in that place, as above. When the file is followed again
    (`refreshConversation`), the new read is spliced in from its first request (`ClaudeTranscriptWindow.splicing`).
  - Claude Code's notice that a background command or agent finished (`origin.kind` "task-notification", a
    `<task-notification>` block) is read as the entry that opens the turn answering it, and shows on screen not as the
    person's bubble but as a "Background task" notice line (`ClaudeTaskNotification`, a summary). The previous turn's
    final answer stays that turn's answer. It is not an edit or rewind point.
  - A message Yardlet sends a task on the person's behalf is a `YardletSystemNotice` (`Domain/YardletSystemNotice.swift`),
    sent through `deliverMessage(.systemNotice(…))` or `HarnessUserInput(_:)`: the line after a `browser_handoff` that
    outlived its turn ends (Done with the page's address and title, Decline, a code entered from the phone), and the
    continue after a quit, a sleep, a usage-limit reset or a move to another account. A browser handoff notice is a
    `<yardlet-system-notice kind="…" …>` block around the sentence the agent reads; the continues keep the Claude app's
    own words. Both projections, the remote and `read_task` read it back (`YardletSystemNotice.parse`, which also takes
    the plain sentences written before the block, and takes a block only when it is exactly what Yardlet writes) and
    draw it not as the person's bubble but as a quiet line with Yardlet's short words ("Finished in browser ·
    mail.google.com", "Continued after usage limit reset"). It is not an edit, rewind or file restore point. Held in the
    queue it shows those words and cannot be edited, as another task's message is (`QueuedFollowUp.isNotFromPerson`),
    and a turn it opens announces its end only when the turn before it was the person's, as a background task's notice
    does (`TurnCompletionAnnouncement`).
    `SystemNoticeLintTests` keeps those sentences in that file and keeps literal words out of `HarnessUserInput(text:)`.
  - A prompt sent by Claude Code's own schedule is also an entry that opens its turn (`ClaudeScheduledPrompt`). Stored
    shape (Claude Code 2.1.299): `CronCreate` jobs and `/loop` wake-ups are `type: "user"`, `isMeta: true`,
    `promptSource: "system"`, `turnOrigin: "scheduled"`, a new `promptId`, `turnPosition` and `queueSkipAttachments`
    (the CLI writes every queued prompt that has a `wakeupSource` this way, so the stored shape is the same in both
    cases), and a Claude app scheduled task is not meta and is a `<scheduled-task name="…" file="…/SKILL.md">` block with
    `origin: {kind: "task-notification", subkind: "scheduled-trigger"}`. The entry carries
    `TranscriptEntry.origin = .scheduled` (left out of the stored shape when absent), and shows on screen not as the
    person's bubble but as a box folded to two lines under "Scheduled check-in" on the left ("Scheduled task: {name}"
    when there is a name, the Claude app's wording), and in `read_task` as "Scheduled task: …". It is not an edit,
    rewind or file restore point (scheduled prompts have no `file-history-snapshot`). Continuation entries with the same
    `promptId` (`isMeta`, `turnCompanion: true`, "Your response above was cut off mid-stream…") and compaction summaries
    that inherited the turn's origin (`isCompactSummary`) are left out and kept within the same turn.
  - In an attached task, when the CLI starts a turn from a command in its own queue (a scheduled prompt, a background
    notice, a message from another session), stream-json carries only `command_lifecycle` (`started`, `command_uuid` =
    the stored entry's uuid) → `system/init` → the answer → `result` → `completed`, with no `user` frame
    (`--replay-user-messages` does not replay scheduled prompts either). The history is written every 100 ms, so the
    entry is not there yet at `started`. When a `started` for a uuid Yardlet did not send arrives while no turn is
    running, the adapter emits `providerStartedTurn(messageID:)`, and the app opens a turn without a request
    (`origin = .provider`) in that place, then finds that uuid's line in the last 1 MiB of the file (looking again from
    0.15 s up to about 10 s) and fills it with the same projection as the rules above
    (`ClaudeSubagentTranscriptReader.request(savedUnder:sessionID:)`, `TranscriptBuilder.settleRequest`). It only reads
    and writes or sends nothing. If it never finds the line, the turn stays without a request.
  - Compaction: the reads that show the conversation (`readNewest`, `readEarlier`, `readConversation`) do not stop at a
    compaction boundary but connect the earlier history through `logicalParentUuid`. The boundary shows as a compaction
    marker (`.compaction`, with the token count from `compactMetadata`), and the summary (`isCompactSummary`,
    `isVisibleInTranscriptOnly`) is hidden. Edit and fork points (`readSession`, `conversationPoints`) still stop at
    compaction.
  - A slash command is saved as two `user` records of Claude Code's own (2.1.322): the command,
    `<command-name>/compact</command-name>` with its `<command-message>` and `<command-args>`, and what it printed,
    `<local-command-stdout>` or `<local-command-stderr>`, after an `isMeta` `<local-command-caveat>`. They read as the
    live stream showed them (`ClaudeLocalCommand`): the command as the request it was sent as (`/compact` with its
    arguments), and the output as the stream's `local_command_output` card. Claude saves a compaction before the
    `/compact` that ran it; its marker is shown after that command, as it was live. A compaction Yardlet made while
    the task was idle (`idle_compactions` below) reads as it showed live: its `/compact` opens a turn with no request,
    the marker carries the idle note, and the output is left out. None of them, nor a compaction's summary, is an edit
    or rewind point. A failed `/compact` is saved as a `system/local_command` record with `commandOutcome.kind: failed`
    and the diagnostic in `<local-command-stderr>`. It can end the saved chain. The live stream sends the same outcome
    on a synthetic assistant message in `local_command_run` and `local_command_outcome`. Both forms show a failed
    compaction marker with the provider's reason. The bare command opens the turn without a request bubble, and custom
    arguments stay visible.
  - A request Claude Code could not make (a server or connection error, a refused sign-in, a safeguard) is saved as an
    assistant record of its own, `<synthetic>`, with the error's category in `error` and `isApiErrorMessage`. The
    stream sends that record and then a `result` in the same words, the turn's error card, so live the record is left
    out; it shows where it stood only when what follows is not such a `result`. The saved conversation keeps no
    `result`, and the record reads as that card (`ClaudeSessionProjection.errorNotice`). A plan limit's reads as its
    limit card.
  - For an attached task, everything from the first turn on (including what the runtime streamed) stays as it is, and
    the turns read are put before the boundary entry (`TranscriptBuilder.replaceEntries(before:)`). In the conversation
    this is `ConversationEarlierTurns.providerFile`, and the marker disappears once the read reaches the start.
  - If the saved reading position is an entry that was visible last time but lies outside the newest part, Yardlet reads
    further back until that entry comes in (up to 8 MiB, `placeBytes`).
  - If the newest part holds fewer turns than a conversation draws when it opens (10,
    `ConversationTurnWindow.initialTurnCount`), as when its turns saved screenshots or other large outputs, Yardlet reads
    further back until it holds them (up to 8 MiB). Shown in place of the read cache, the newest part alone could be
    shorter than the conversation's view.
  - Following and reopening (`refreshConversation`) rereads only the newest 1 MiB, and if the request of its first turn
    is among the visible entries, replaces from that point (turns loaded earlier and the window stay). If it does not
    meet them at a request, it reads further up to 8 MiB, and if it still does not meet them, it starts over from the
    newest part.
  - Limits: reading the main conversation is not refused at 20,000 lines (it is bounded by the bytes read at once).
    Reading subagent conversations still stops at 20,000 lines. The entry limit of a Claude task is the entries read +
    2,000 (`TranscriptBuilder` at most 200,000). The read cache keeps at most 500 entries.
  - Edit, fork and file restore (`readSession`, `conversationPoints`) and subagent conversation reads keep an 8 MiB
    limit.

## Reading task resource usage

Task resource usage only reads `sessions/<pid>.json`, to attribute Claude conversations that another app runs to Yardlet
tasks. It follows the same rule as "Claude conversations held by another app" above: the task's provider session ID must
be in `sessions` of the config folder the task's account uses (a Session Switch account folder follows one link to the
shared folder), and Yardlet's child and grandchild processes are excluded. In addition, if the file's `startedAt`
differs from the start time of that pid's process by more than 30 seconds, the file is treated as a stale file whose ID
another process took over, and skipped. If `entrypoint` is `claude-desktop` it shows "Claude app", otherwise "Another
app". Only changed files are reread (by modification time and size), and files of 64 KiB or more or of another shape are
skipped. It writes or moves nothing, and does not change the task's provider ID, account, scope or history.

## Moving a task to another project

A task row's context menu, the task actions menu and the command palette offer "Move to project" (the other visible
projects, in the sidebar's order) and, for any task in a project, "Move to Chats" (`TaskProjectMove`); another Mac's
window offers the same through `taskAction.move` (docs/REMOTE_PROTOCOL.md §15.32). A task's row dropped on a
project's row in the sidebar moves to that project the same way, when its menu offers that project; the row shows it
can take the task while it is dragged over it.

A chat can become a project of its own folder too: for a task in no project whose folder no listed project holds
(`TaskProjectMove.Options.canMakeProject`), "Move to project" ends with "New project" (the palette's "Move to new
project"), and dropping its row on the sidebar's Projects title does the same. With no projects the sidebar lists no
Projects title until a chat that can become one is dragged, and only while the drag lasts (`SidebarChatDrag`). SwiftUI
tells the sidebar when a drag starts and ends from macOS 26; on macOS 15 the title stays as the projects list it, and
the chat's menu offers New project. Either way a New project sheet asks first (`NewProjectSheet`): the name, the
chat's folder as the primary one and any other folders added there. Cancel makes nothing and leaves the chat in Chats;
Create makes the project and moves the chat. Another Mac's window does not offer it. The storage contract is as follows.

- **A chat made a project keeps its folder:** `AppModel.makeProject(from:name:additionalRoots:)` moves the task by ID,
  as below, into a new project of the task's folder under the name the sheet confirmed. The sheet offers, for a chat's
  folder (`ChatWorkspaces`), the task's title as Chats lists it (`TaskProjectMove.projectName(for:)`: the agent's own
  title or Yardlet's fallback, so no model turn starts), and for any other folder its name, as Add project names one. A
  hidden project of the folder, which Remove project leaves, is taken instead and shown again: the sheet offers its own
  name, primary folder and other folders (`AppModel.newProjectRequest(for:)`), and the folders it lists on Create are the
  ones the project keeps besides its primary folder and the chat's. The
  project is added, as Add project adds one for a folder, or shown again only once the move is saved, so a move that
  fails leaves the projects as they were. The folder stays where it is under its name (`new-chat-4`). Other tasks in
  the folder that were not moved to Chats are listed in the project too, by the folder rule below. A task moved to
  Chats from its project's own folder goes back with a move to that project instead.
- **Only three columns of the index row change:** `project_id` (the project moved to, NULL for Chats),
  `additional_roots` (`TaskProjectMove.additionalRoots`: the project's roots minus the task folder and, for a worktree,
  its origin root, or empty for Chats) and `moved_to_chats` (`INTEGER NOT NULL DEFAULT 0`,
  `SessionRecord.isMovedToChats`: 1 after a move to Chats, 0 after a move to a project). `SessionStore.moveSession`
  writes them with the existing upsert. `workspace_path` (cwd), the provider session ID, storage scope, account binding,
  runtime, title, status, pin, unread, recent activity (`updated_at`) and the worktree origin columns stay as they are.
  Native history, homes and authentication, drafts (keyed by task ID) and read state are not touched, no file on disk
  is copied or moved, and nothing is written to the provider (no Codex `thread/metadata/update`).
- **Where a task is listed:** a task's project is, in order, the one its stored ID names, none when `moved_to_chats`
  is 1, the one holding its folder, and the one holding its worktree's origin (`ProjectProjection.project(for:in:)`).
  A folder becomes a project when the person adds it (Add project, New project on a chat, `create_project`), when the
  person starts a task in a real folder chosen via Choose folder… (New task or a suggestion's Options), or when a
  conversation in a real folder is imported or followed from another app (mapping linked Git worktrees to their main
  repository root). Chat folders (`ChatWorkspaces.isChat`), agent-initiated `create_task`, and relaunches never
  auto-create a project; any task in no project is listed under Chats (`ProjectProjection.isChat`). A new
  or imported task in the folder of a hidden project is kept in Chats (`moved_to_chats` 1, `AppModel.startsInChats`)
  and does not show the project again, even when a child task, a suggestion or a schedule names that project; the project's earlier tasks stay hidden with it. The sidebar, the menu bar, `list_tasks`, the place
  a title bar or menu names (`ProjectStore.displayName(for:)`), the phone's snapshot and another Mac's window all
  follow this one rule. A task moved to Chats from a project's folder keeps working in that folder, without the
  project's other roots, as a chat has none; a task made from it (a fork, a new chat, a subagent, the original of an
  edited conversation, or `create_task` in its own place) is listed in Chats too.
- **A relaunch does not undo it:** a moved task belongs to its project by ID, and a task moved to Chats keeps
  `moved_to_chats`, so the once-only folder settings conversion does not create a project from its folder or show a
  hidden project of its folder again. Rows written before the column read as 0 and
  stay where their folder puts them. An earlier build ignores the column and its saves leave it as it is; a move to a
  project there sets `project_id`, which is read first. Importing again only opens the existing task with the same
  provider ID and does not change the row.
- **When the additional roots reach the harness:** on attach (`runtimeWorkspaceRoots` of `thread/start` and
  `thread/resume`, `--add-dir` when launching Claude). An attached task keeps its running turn and session, and the new
  roots are passed the next time it starts or attaches again (relaunch, resume after a lost connection).
- **Import does not use the Codex app's projects:** threads from `thread/list` and `thread/read` on the codex-cli
  0.157.1 App Server have a `projectId` field, but the Codex app keeps the result of a move in its own global state
  (`THREAD_PROJECT_ASSIGNMENTS`) and tells the App Server with `thread/metadata/update {threadId, projectId}` only when
  its server project feature is on, so the field is normally `null`. Import placement therefore follows the folder rules
  above. When that feature is on and `projectId` arrives, the roots could be read with `project/read` (a method in the
  binary that Yardlet does not call) and used for placement.

## Reading pull request links

For a task's pull request, Yardlet reads from a Claude Code task's history only the
`{"type":"pr-link","sessionId","prNumber","prUrl","prRepository","timestamp"}` records that the Claude Code CLI writes.
The rule is the same as for reading the conversation: with the provider ID stored on the task, the one file with that ID
under `projects` in the config folder the task's account uses (following only one link and rejecting links and FIFOs
below it, `ClaudeSubagentTranscriptReader.pullRequestLinkScan`).

- The first read goes backward from the end of the file 1 MiB at a time, up to 8 MiB, and lists each pull request
  once, the most recently written first, up to 8 (`ClaudePullRequestLinkScanner`). After that, if the same file
  (device, inode) has not shrunk, only the appended bytes are read, and a line still being written at the end is read
  next time. A changed or shrunk file is read from the end again.
- The path of the found file under `projects` is kept in memory, and the next scan reads it without searching the folders
  again if it is still the same file (device, inode). If it is gone or a different file, it is searched for as the first
  time (two files with the same name are rejected).
- Only the record's number, URL and repository are kept in memory (per task). Conversation text is not kept, nothing is
  written or moved, and there is no model turn, attach or authentication change. If the history has no such record,
  Yardlet asks `gh` with the folder's branch (reading only Git files).
- Claude Code records only the pull request it is on, so a session that opened several can name just one of them. The
  Claude app keeps the whole list in its session file, as `prs` (`prNumber`, `url`, `repo`). Yardlet adds the web links
  from there, for the conversation with the same ID, after the ones in the history.
- The first one is the task's current pull request, which the sidebar mark follows. The others show beside it in the
  title bar and below it in the Changes card. Yardlet asks `gh` about the others only while the task is open in front,
  starting when it is opened, also when its sidebar row was already showing.
- In the Changes card each open pull request has its own checks, reviews, merge menu and auto-fix choice
  (`PullRequestDetailCenter.key(taskID:other:)`), read once `gh` has said that it is open. A merged or closed one that is
  not the current one shows its badge and title only. Auto-fix for any of them writes to the task, and the choice stays
  with its pull request when another one becomes current: a new pull request starts with no choice. The question about
  auto-fix is asked for the current one only.
- GitHub keeps "changes requested" until the reviewer reviews again. Yardlet shows it as waiting for that reviewer once it
  is their turn (`PullRequestReviewTurn`): the pull request's author commented after the reviewer's last review or
  comment, or asked them for another review, which GitHub shows by leaving them out of `latestReviews`. New commits alone
  don't count, because they can be half-finished. A later comment or review from the reviewer brings "changes requested"
  back, also in the card when GitHub lists that review as a comment only. After asking for another review it stays
  waiting until the reviewer submits one: GitHub's answer has no time for the request, so an ordinary comment from them
  doesn't change it. With several reviewers the badge waits only when all of them have been answered. A draft review
  that wasn't submitted doesn't count. This changes only what is shown; whether the pull request can be merged is still
  what GitHub says. GitHub also keeps the request after a merge, so a merged or closed pull request shows its approvals
  only (`PullRequestDetail.standingReviews`).
- Auto-fix acts only for the current pull request and for the others the task lists, because only those have a switch to
  turn it off. A pull request that is neither keeps its choice, but Yardlet doesn't ask `gh` about it or send turns for
  it until the task lists it or it is current again (`PullRequestAutoFixRecord.isActive`). `isListed` is saved with the
  choice, so auto-fix for a listed pull request goes on after a restart.
- A pull request that either `gh` answer reports as merged or closed shows as such, also when the card's own details
  were read while it was open.
- `gh` runs in the task's folder, or in the home folder when that one is gone (`LocalGitHubCLI.startFolder`), so a pull
  request known by its link still updates.

## A task's parent link

Sidebar nesting records the task a task was started from in that task's index row only.

- **Column:** `sessions.parent_task_id TEXT`, nullable, the parent task's Yardlet ID (independent of the harness).
  Existing rows are NULL (top level), earlier builds without the column do not read it, and their saves (only the listed
  columns of `ON CONFLICT DO UPDATE`) do not clear the value. The `inherited_context` JSON is not used because it is
  the conversation context of side chats and forks (a value there changes the send and edit paths), and
  `provider_options` is not used because it holds the harness's launch arguments. The provider session ID, storage
  scope, account, task folder, history, drafts and recent activity stay as they are.
- **When it is written:** when a task is created (fork, subagent, opening the original, import), when
  `SessionStore.linkParents` fills in empty links only, or when the person moves the task in the sidebar (below). An existing link is not overwritten, and a link to the task
  itself or one that makes a cycle is dropped. A link is not activity, so the task keeps its place. Archive and
  unarchive leave the link as it is. Restoring the index also reads the archived rows' links
  (`SessionStore.archivedParentIDs`), so the sidebar nests a task whose parent is archived under the nearest ancestor
  it lists; nothing is written for it.
- **Reusing a child task:** reusing an existing child task and linking the parent the provider reports (including
  import and thread reads) compare not only the harness and provider ID but also the stored `environmentScope` and the
  whole account binding. The default account's null binding is told apart from separate accounts, and even with the same
  account ID, a task is not reused if its storage home differs. A new child task keeps the parent's `projectID`,
  `additionalRoots` and `isMovedToChats`. These values are used for resume's `runtimeWorkspaceRoots`, the MCP task folder scope and project
  instructions (including when they are turned off for the project). Before opening a subagent conversation, and after
  creating or resuming a new child task, Yardlet checks that the parent's stored session identifiers are still the same,
  and if they changed, discards only the child task it just created. History, drafts and reading positions in other
  storage scopes stay.
- **What is read from the Claude app:** from `ClaudeDesktopSessionCatalog`, the same as for the import list (the Claude
  app's `local_*.json`, read only, with the same size and count limits), it additionally reads only `sessionId` (the
  app's `local_` ID), `spawnedFrom.sessionId`, `forkedFromSessionId` and `lineageDetached`. It links only when the
  `cliSessionId` of both the child and the parent are provider IDs of Yardlet tasks. The Claude Code CLI history does
  not have this relation (CLI 2.1.291 does not know `spawnedFrom`). It reads at every import (linking from the list, and
  for Claude rereading the files to also link children imported earlier) and once at a launch where the preference
  `Yardlet.taskLineage.claudeAppLinksRead` is not yet set, which then sets it. If there are no Claude tasks or all have
  links, it does not read.
- **What is read from Codex:** `forkedFromId` from `thread/list` (the import list), and `forkedFromId` and
  `parentThreadId` when a thread is read (`thread/read`, `thread/resume`, fork). There are no extra requests.
- Nothing is written to native history, Claude app files or Codex threads, and there is no model turn, attach or
  authentication change.
- **Moving a task in the sidebar's families:** a task row's menu has "Move up one level" (for a task drawn under a
  task that is itself nested: it goes under the task that one is drawn under), "Detach to top level" (for any nested
  task) and "Move under task" (the tasks of the same list it can go under, in the order shown), and a task row dragged
  onto another task row goes under that task, while one dragged onto the top or bottom quarter of a row goes beside it,
  at that row's level, as Finder and Mail move a folder in their sidebars (`TaskNesting`). The row shows where: an
  outline for under it, a line from the row's level for beside it, nothing where it cannot go. The menu and drops go by
  the rows as drawn. The sidebar draws three levels (`SidebarProjection.deepestNesting`), and a task an agent started
  further down is drawn at the third, under the task its own parent is drawn under; "Move up one level" moves it one
  level up from there, and nothing goes under a task drawn at the third level. A task moves only within the list that
  shows it (a project, Chats, Pinned), because the sidebar nests a task only under a task of its own list and going to
  another project is its own command, which changes the roots its harness gets (`TaskProjectMove`); it never goes under
  itself or a task under it, archived tasks in between included. The tasks under it go with it. A task list grouped by
  state mixes the projects' lists, so its rows offer no move there, and a task dropped on one of them joins it in a split
  view; the families it shows are the ones the list grouped by project nests.
- **What a move writes:** `parent_task_id` becomes the new parent (NULL for the top level) and the column
  `sessions.lineage_detached INTEGER NOT NULL DEFAULT 0` becomes 1 (`SessionRecord.isLineageDetached`,
  `SessionStore.nest`, `SessionStore.detachFromParent`). The tasks under the moved one that the move would leave deeper
  than the third level go flat under the task the sidebar draws them under, the one at the second level above them
  (`TaskNesting.flattening`, worked out from the lists as `AppModel.sidebarLists` lays them out, so a move from another
  Mac's window does the same): their `parent_task_id` becomes that task, their `lineage_detached` becomes 1, and
  `sessions.placed_started_from_task_id TEXT` (nullable, `SessionRecord.placedStartedFromTaskID`) keeps the task each
  was started from. The moved task's own `placed_started_from_task_id` is cleared. A move under a task drawn at the
  third level is refused and writes nothing. Links an agent made further down stay as they are until the person moves
  one of those tasks or a task above them. `linkParents` and `TaskLineage.links` do not link a task with 1
  again (import, reading Claude app files and reading Codex threads alike). Existing rows are 0, earlier builds that do
  not know the column do not read it, and their saves do not clear the value. Re-linking by such an earlier build cannot
  be prevented (that build does not know the mark). A move is not activity, and archive and unarchive leave the link and
  the mark as they are. Sessions detached in the Claude app (`lineageDetached`) are imported without a link, but tasks
  that already have a link in Yardlet stay as they are (links are not overwritten).
- **Where the sidebar lists a task and who started it:** the link is where the sidebar, `list_tasks`, `read_task`'s
  `childTaskIds` and the Agents card list the task; the phone app gets the task the sidebar draws it under
  (`parentTaskId`, docs/REMOTE_PROTOCOL.md §4.1), which after a move is the link. What follows from who started it reads
  `SessionRecord.startedFromTaskID`, the link unless the mark is 1, and then `placed_started_from_task_id`, which only a
  task placed flat by a move has: the sentence naming a message's sender as "the Yardlet task that started this one",
  the child tasks that go with an agent's own `archive_task` (a task the person moved stays, as a session detached in
  the Claude app does not go with its parent; a task placed flat goes with the task that started it), the browser
  profile a new task's cookies start from, and the routing ledger's origin. `create_task`'s `notify` reports to the task that called it,
  wherever either task is listed later.

## Outcomes of task suggestions

Task suggestion chips ("Task suggestion tools" in [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md)) do not store the
suggestion itself. What was suggested is the `spawn_task` call and Yardlet's answer in the harness history, and Yardlet
keeps only what happened after that, next to the task.

- **Storage:** `UserDefaults` `Yardlet.taskSuggestions.<task ID>` = `{"version":1,"resolutions":{"task_1a2b3c4d":{"outcome":"started"|
  "dismissed"|"sentHere","at":…,"startedTaskID":…}}}` (`sentHere` is "Do it here"; earlier builds that do not know it
  cannot read the outcomes of a task that has this value and clear them), the latest 100 per task (the same limit as the
  Claude app's `resolvedBackgroundTaskSuggestions`). The index schema, `provider_options` and the task view state
  (`Yardlet.taskWorkspace.<id>`, cleared on archive) are not used.
- **Archive and delete:** archive and unarchive leave it as it is, and deleting the task deletes it too.
- **Draft:** the new-task draft (`home` in `~/.yardlet/drafts/drafts.json`) has an optional field `suggestion` (the
  suggesting task's ID, the suggestion ID, title, prompt and `parentTaskID`, the parent task ID the agent set with
  `parent_task_id`; without it, the suggesting task). It goes away when the draft is cleared or a task is created from
  it. Older drafts without it are read as they are. The chip's "Options" is a popover and does not open the draft, so
  nothing writes this field now; drafts that already have it are read. Values chosen in Options are not saved (they last
  only while the app is running).
- **The task created:** its parent link (`sessions.parent_task_id`) is the suggesting task (or the task the agent gave
  as `parent_task_id`), and if the prompt was not edited, its title is the suggestion's title with `title_origin`
  `manual` (the harness title does not replace it). A task created with "Start", which starts right away, inherits the
  account (`connection_binding`) and `provider_options` (model, effort and permissions, without next-message
  suggestions) of the task that became its parent, and gets a new provider session ID and storage scope like any other
  new task. A task created from the draft of "Options" is the same as any other new task.
- **Do it here:** sends `Do this task here: “title”` to the suggesting task through the same path as the composer.
  The instruction is in English in every app language and quotes the suggestion in its original language. The
  harness records it as the person's message.
- Nothing is written to harness history or Claude app files. The Claude app's `backgroundTaskSuggestions` and
  `resolvedBackgroundTaskSuggestions` are not read.

## Antigravity CLI conversations

Antigravity CLI keeps its conversations in `~/.gemini/antigravity-cli` (`conversations/<id>.db`, `brain/<id>/` and the
index `conversation_summaries.db`). Yardlet itself writes nothing there; the CLI does as tasks run, and Yardlet reads the
index and logs (`AntigravityConversationStore`), and, for the pictures a conversation's `generate_image` saved, the logs
of the subagents it started (`.system_generated/subagents/`), since no ACP update carries a subagent's work. The one thing
Yardlet removes there is the CLI's extra copies of Yardlet's tool schemas, described below.

- **How Yardlet runs it:** from 1.4.11 the CLI serves the Agent Client Protocol (`agy acp`, documented by `agy help acp`),
  and Yardlet runs it as it runs the other ACP agents: one `agy acp` process per account and storage, `session/new` for a
  new task and `session/load` for one that continues. A session no task uses any more (the task detached, or its
  subagent run ended) is closed on a process other tasks still use with `session/close`, which the CLI advertises; the
  last task to leave a process ends it. CLI 1.5.27 answers `session/close` but keeps the session's MCP server processes
  running until `agy acp` exits, so only the end of the process frees them. Another ACP agent that advertises
  `sessionCapabilities.close` is treated alike, and one that does not keeps such sessions until its process ends. The
  memory saver detaches an idle ACP task earlier than a Claude or Codex thread: unseen for thirty minutes (versus three
  hours), beyond four idle loaded ones (versus ten), and down to two under a memory warning (versus five);
  `HarnessMemorySaver`. It also recycles a shared ACP process whose physical footprint reaches 1.5 GiB and whose
  sessions have all been idle for at least two minutes, by detaching every session on that process (including
  on-screen ones) so the process stops and its memory is freed. Both require the agent to advertise `loadSession`, so the next
  message loads the same conversation again. Tasks in Bypass permissions share a second process,
  `agy acp --dangerously-skip-permissions` (see Saved options). Antigravity turns run only over ACP. An earlier version
  starts no conversation: its tasks say to update the CLI (Settings › CLI Updates or `agy update`), and the next request
  reads the version again (`AntigravityTransport`; `--version` runs again only when the file changes). A version that
  could not be read runs over ACP, and a CLI that cannot serve it shows its own error.
- **One store:** `agy acp` keeps its sessions with the CLI's own conversations, so a task's provider session ID is the
  conversation ID that `agy --conversation <id>` and `/resume` continue in a terminal. A task an earlier Yardlet started
  in print mode (`agy --print`) continues over ACP with nothing moved; one that never ran a turn kept its local ID as a
  stand-in, and over ACP it starts a conversation instead.
- **What running over ACP leaves:** `session/new` creates the conversation when the task attaches, before its first
  message, as the CLI does for any ACP client; a task removed without a message leaves an empty conversation, which
  `/resume` does not list. Each `agy acp` process writes a small file in `implicit/`, and a session given the Yardlet MCP
  server keeps that server's tool schemas in `mcp/<server>/`, as the CLI does for its own servers. A turn that Yardlet's
  quit, update or crash cut off continues at the next launch, under the restart setting, as a Claude Code turn does: the task
  loads the same conversation again (`session/load`) and sends the Claude app's continuation words as its next prompt,
  which the CLI keeps as a user step of the conversation (`RestartResumePolicy`); the CLI's own clients continue nothing,
  and its server only tells the model at that prompt that its subagents stopped with the restart. Turning Yardlet off or
  removing it leaves these as the CLI wrote them.
- **Schema copies:** the CLI writes a server's schemas (`<toolName>.json`, `instructions.md`, about 2 MB for Yardlet's)
  when the server starts for a session and when its tool list changes, and its prompt tells the model to read them there,
  so they have to stay while the process runs; it does not remove them afterwards. Yardlet names each task's server
  `yardlet_` and 8 hex digits of its spec's digest (docs/CONNECTORS.md, "Antigravity"), so each task attached to a process leaves
  a folder behind; a `mcp/yardlet/` folder is from an earlier Yardlet.
  Yardlet removes a `yardlet_<hex>` folder whose newest file was written before the oldest running `agy` started (any of
  them, when no `agy` runs): every process writes the copies its sessions read after it starts, so such a folder belongs
  to no running process, and a later one that needs it writes it again. This runs in the background after an `agy acp`
  process Yardlet started has exited, and once at launch for what a quit or crash left; a process Yardlet starts waits
  for a sweep in progress (`AntigravitySchemaCopies`). A process counts as `agy` under the CLI's own name, the name of
  the executable Yardlet runs and, for a link, of the file it leads to (the name the process table gives); the launch
  sweep counts every Antigravity CLI install Yardlet finds, and the earlier version run in place of one, since a process
  of an earlier run may still be running. `mcp/yardlet/`, other servers' folders and anything written since
  the oldest running `agy` started stay, nothing is removed while the process table cannot be read, and QA runs, fixtures
  and tests remove nothing there.
- **Saved options:** a task keeps its model, effort and permission mode under the names print mode used (`model`,
  `reasoningEffort`, `permissionMode`, and the earlier `executionMode`), and over ACP they become the session's `model`
  and `thought_level` (`AntigravityACPOptions`). A model variant print mode saved (`gemini-3.8-flash-low`) is that model
  with that effort. The models are the ones `agy acp` offers Yardlet, which names itself in `clientInfo`; the CLI offers
  its Claude and GPT models only to the editors it lists, so a task that kept one says so when it attaches and runs on
  the session's model. `agy acp` asks a client to approve a step only while a `session/prompt` streams, and its session
  mode (`mode`, from 1.5) decides what it approves without asking: `default` asks for each step the person's settings
  do not allow, `accept-edits` approves file edits in the workspace, and `auto` (offered where the CLI gives the account
  Auto mode, from 1.5.4) approves edits and safe commands and asks before irreversible ones. None approves every step.
  The permission menu is the one control for this: Default and the other modes the session lists, in the CLI's order,
  then Bypass permissions. Choosing a mode sets the session's `mode` (`session/set_config_option`) at once, also while
  a prompt runs, and Yardlet shows each request the CLI still asks. The menu shows the mode the session reports, so a
  task that attaches sends its saved mode only when the session is on another, and a saved mode the session does not
  list (Auto kept from another account) runs as Default. The CLI's own `plan` ("Plan carefully before executing a
  task") is a way of working rather than of approving, and is not offered. Plan in the menu is Yardlet's: read-only runs
  and tasks from print mode keep it, Yardlet answers no to every request, and the session stays on `default`. Bypass
  permissions runs the session on the `agy acp --dangerously-skip-permissions` process, which approves for itself,
  also in the turns the agent starts between prompts, and still blocks the commands on the CLI's own system denylist.
  Choosing Bypass permissions, or leaving it, loads the conversation on the other process (`session/load`), sets the
  task's model, effort and mode there again, since a loaded session starts on the CLI's defaults, and closes it on the
  process it left (`session/close`), or ends that process once no task uses it. This happens between prompts: Bypass
  permissions chosen while a prompt runs takes effect when the prompt ends. The new-task screen offers the modes a
  session last listed, and before any has, Default and Bypass permissions. Print mode's agent, sandbox and review
  choices are left alone.

- **Index `conversation_summaries.db`:** the `/resume` list of `agy`. It is in WAL mode, so opening it read-only can
  still create `-wal` and `-shm`, and Yardlet makes a copy (with `-wal` if present) in a 0700 temporary folder, reads it
  and deletes it right away (64 MiB limit). Columns read: `conversation_id`, `title`, `preview`, `step_count`,
  `last_modified_time`, `workspace_uris` (a JSON array of file URIs), `parent_conversation_id`, `nesting_depth` and
  `app_data_dir`.
- **What is imported:** rows whose `app_data_dir` is `antigravity-cli` (rows of the app, `antigravity`, are left out
  because the CLI can continue them only after copying them into its own store from the Other tab of `/resume`), with
  `nesting_depth` 0 (subagent conversations excluded), `step_count` > 0, its own file in `conversations/` (`<id>.db`, or
  `.pb` from older CLIs; earlier CLIs removed all but the newest 500 at startup and left their rows in the index) and a
  known folder. A conversation an `agy acp` process ran lists every folder that process served, sorted, so its own
  folder is the one Yardlet opened it in when Yardlet started it: its task's (the local index, listed or archived), or
  a `run_agent` subagent's, which Yardlet notes as the subagent starts in `~/.yardlet/agent-runs/<host task>/antigravity-conversations.json`
  (`{conversation ID: folder}`, the host task's kept subagents' folder, removed with them when the task is deleted).
  Otherwise it is the one `cache/last_conversations.json` (folder → ID) names for it, else the only one in its
  `workspace_uris`. One whose own folder is not known (another client's, or a subagent's from before Yardlet noted
  them) is in the import list of each folder it lists and is imported there, and the list of every folder shows it
  under the first. An imported task has provider session ID =
  `conversation_id`, the `.native` scope and no binding (Antigravity has a single keychain sign-in), and is detached.
  The title is the `title` the CLI made (or else the first line of `preview`), and the parent is
  `parent_conversation_id`. A conversation already imported opens the existing task. The CLI also records the
  `--add-dir` folders of a conversation's first turn in `workspace_uris` and restores them when continuing, so Yardlet
  does not pass its own folder to Antigravity. The conversation's folders are only the user's work folders.
- **Log `brain/<id>/.system_generated/logs/transcript_full.jsonl` (or else `transcript.jsonl`):** when a detached task
  opens, and while it is visible whenever the size or time changes, the last 8 MiB is read. Records `{step_index, type,
  source, status, created_at, content?, thinking?, tool_calls?, error?, input_tokens?, …}`: `USER_INPUT` (the request
  is inside `<USER_REQUEST>`, and the CLI metadata after it is dropped), `PLANNER_RESPONSE` (thinking, tool calls
  `{name, args}` and the answer), `GENERIC` ERROR (a failed call, step number = response step + 1 + call order),
  `CHECKPOINT` (a context compaction, automatic or `/compact`: `source` `SYSTEM`, `status` `DONE`, the summary that
  replaces the history in `content`, and the summarizing request's `input_tokens`, `cache_read_tokens` and
  `output_tokens`) and `SYSTEM_MESSAGE` (not shown). A `CHECKPOINT` shows as the shared compaction marker, completed
  for `DONE` and failed for `ERROR` (other states are skipped), with `input_tokens + cache_read_tokens` as the size
  before; the log has no size after. Tool output is not in the log.
- **Relation to the cache:** Yardlet's read cache (`~/.yardlet/transcripts/<task>.json`, including live output) is kept
  until the log has more requests. If the cache is empty (import, unarchive) or the log has more requests, the view
  switches to the log and then rereads it on every change. When the task attaches (a turn is sent), this state is
  forgotten and decided again from scratch. A failed read leaves the cache and ID as they are.
- **Turns the agent starts itself:** when a subagent or background task ends, the CLI writes a system message into the
  conversation and the agent answers it with no request from anyone. `agy acp` streams a conversation only while a
  `session/prompt` runs, so such a turn reaches no client until the next prompt, whose stream first sends the steps it
  held. Between prompts the adapter reads what is added to the log (`AntigravityAgentTurnFollower`: the log's size every
  2 seconds, the new lines when it has grown, nothing of what was there when the prompt ended). The first
  `SYSTEM_MESSAGE` starts a turn: the task runs, the thinking, tool calls and answers show as the log has them, and a
  response with no tool calls ends the turn, with the unread mark and notification of any turn. Stop sends
  `session/cancel`; a message sent meanwhile is a prompt that takes over. A step waiting for an approval reaches no
  client between prompts either, so a turn that adds nothing to the log for 5 minutes leaves the task ready, and the next
  prompt delivers that step. When the last response's tool calls do not all have a result by then (the CLI logs a call's
  result once it has run), the turn ends as any turn does, so a task waiting on this one hears that it stopped, with a
  row of its own, as print mode's list of what it could not ask about: a step is waiting for approval or still running,
  and a message continues it. It is no failure, since the step may only be slow; in Bypass permissions no step waits for
  approval and the turn only goes ready. The next prompt's stream repeats what the log showed; that is dropped
  (`AntigravityRedelivery`), texts by their words, which are the log's exactly, and tool calls by their order, since the
  log has no call IDs. A repeat that is not recognised shows twice rather than dropping the turn's own steps.
- **Compaction while a task runs:** `agy acp` sends no update for a compaction; a `/compact` prompt ends with only
  `usage_update` and `end_turn`. So the same follower also runs during a prompt, reading only `CHECKPOINT` lines, and
  hands its place in the log to the follower between prompts and back, reading what is left at each change, so a
  `CHECKPOINT` written while Yardlet is attached shows as a marker live as well as when the log is read back, and none
  shows twice. One outside an agent's own turn shows without marking the task running. When the log file the
  follower reads changes or shrinks, it goes on from the new file's end rather than reading it again.
- **Attachments:** a message carries what the agent's `initialize` offers in `promptCapabilities`, read for every ACP
  harness (`ACPPromptMediaSupport`). `image` lets pictures go as `image` blocks. `audio` (`agy` from 1.5.27) lets the
  composer take a sound file as an attachment, as it does for Codex, and sends it as an `audio` block. With `audio`
  and `embeddedContext` together, a PDF or a video the person attached or referenced (`@file`) goes as an embedded
  `resource` with the file's `file://` URI, MIME type and base64 `blob`. `embeddedContext` alone is not enough:
  earlier `agy` versions offered it but dropped binary resources without a word, and the CLI accepts only
  `audio/*`, `video/*` and `application/pdf` there (`ACPPromptContent`). Each file must be a non-empty regular file
  that is not a link, at most 20,000,000 bytes, and at most 50,000,000 bytes in one message; `agy` refuses media
  over 20 MB with JSON-RPC `-32602`, which then shows as the turn's error. A file that cannot go as media stays a
  path line in the text, as references always were, so an agent without these capabilities gets the same prompt as
  before. The message in the conversation names every file as a path line. `session/load` replays only the text of
  such a message, so a conversation read back from the CLI no longer names the files that went as media.
- **Messages sent while a turn runs:** `agy acp` takes no message while a prompt runs, so by default one sent meanwhile
  waits in Yardlet's follow-up queue and starts the next turn ("Send when this turn ends"; Stop and send cancels the
  turn for it). Settings › General › "Send now in Antigravity tasks (experimental)" (`YardletAntigravityLiveSteer`, off by
  default) delivers a steered message at the running turn's next step instead, through a `PreInvocation` hook
  (`AntigravityLiveSteer`). Turning it on adds the plugin folder `~/.gemini/config/plugins/yardlet-live-steer/`
  (`plugin.json`, `hooks.json`, `deliver.sh`); turning it off removes that folder, and only a folder whose
  `plugin.json` names it. No other Antigravity file is written, and a conversation's workspaces stay its own: a hook
  folder passed with `--add-dir` works too but is recorded in the conversation's `workspace_uris` and comes back when
  the conversation continues outside Yardlet. `agy` reads plugins for every conversation, also outside Yardlet, and
  picks the plugin up at a running process's next turn. While a prompt streams, Yardlet leaves the message in
  `pending/<conversation>.json` as the hook's answer (`{"injectSteps":[{"userMessage":"…"}]}`); before each model call
  the hook takes the file for its conversation with one rename and prints it, and answers `{}` for any other
  conversation. The agent reads the message before its next model call, and the stream reports it as a
  `user_message_chunk`, where its bubble goes, inside the running turn; the log keeps it as a `USER_INPUT` step
  (source `SYSTEM_SDK`), so a later reread shows it once too. Until the hook takes it Yardlet can take it back (edit,
  remove, Stop). A message still in the file when the prompt ends goes back to the queue and starts the next turn, and
  Stop and send cancels the turn as with the setting off. A message with images or with a file the agent takes as
  media (see "Attachments"), and one sent during a turn the agent started itself (which `agy acp` does not stream),
  wait for the turn's end, so their files go as blocks rather than as text.
- **Plan limit and the CLI's other notices:** over ACP the CLI reports nothing structured when its plan limit stops a
  turn. The model request fails with `RESOURCE_EXHAUSTED` (code 429, reason `QUOTA_EXHAUSTED`), which only its own log
  and conversation file keep; the client gets one message chunk the CLI writes itself, `\n⚠ <the service's words>\n`
  ("⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 146h6m30s."), and
  the prompt ends with `end_turn`. The CLI writes its other notices the same way, among them a retry it makes on its own
  ("⚠ API error (attempt 1): …"), so a chunk is the limit only when it is such a notice, names a quota and is no retry
  (`AntigravityPlanLimit`). That chunk ends the turn's text so far and becomes the limit card a Claude Code limit shows,
  its reset read from the Go duration the words give; what the turn did before stays above it. A `run_agent` subagent
  stopped this way ends as failed with the limit (docs/AGENT_BROWSER_TOOLS.md). Nothing continues or moves the task on
  its own (docs/PROVIDER_CONNECTIONS.md, "Continuing after a usage limit"). Every other notice but a retry waits for
  what follows it (`AntigravityNotice`). The CLI takes a step again after some ("⚠ Model produced invalid output.",
  "⚠ The stream was interrupted. Please continue the task you were working on."), and the turn goes on: the next text,
  thinking, tool call, plan or approval request shows the notice where it came, as the CLI's words. A prompt that ends
  with `end_turn` on a notice ("⚠ Agent execution terminated due to error.") failed: the turn ends as one whose request
  failed, with the notice's words as its error, and a `run_agent` subagent ends as failed with those words. The model
  writes its own warning sign with the emoji variation selector (`⚠️`), which the CLI's notice does not have, so it
  stays the model's answer.
- **Title:** the pull path for task titles (`ProviderSessionTitleResolver`) reads `title` from the index. It is not read
  before a print-mode task's first turn (local placeholder ID).
- **Model list:** the collapsed model list a task read is kept in `antigravity` of `model-catalogs.json` (an optional
  field that earlier builds ignore), and the new task view uses it. Over ACP a task reports the session's
  `models.availableModels`, collapsed the same way. The new task and detached task model menus refresh the saved list with
  `agy models`, which names the same models and starts no session, since every ACP session is a conversation the CLI
  keeps. The permission menu a task's session last listed is kept beside it in `antigravityModes`, also optional, for
  the new task view's permission menu; nothing reads the modes without a session.
- Native conversations, the index, logs, settings and credentials are not copied, moved or modified, and reading alone
  causes no model turn, attach or authentication change.

## Reading the last context usage and its history

So that the composer ring and the session rail's Context card still show after a restart, Yardlet keeps the last value a
task showed next to its index row, and rereads it from the harness history when the task opens.

- **Column:** `sessions.context_usage TEXT`, nullable, `TaskContextUsageSnapshot` JSON `{"providerSessionID":…,
  "recordedAt":<seconds>, "provider":HarnessProtocolUsage?, "codex":CodexThreadTokenUsage?}`. Existing rows are NULL,
  earlier builds that do not know the column do not read it, and their saves (only the listed columns of
  `ON CONFLICT DO UPDATE`) do not clear the value. `upsert` does not write it either: only `saveContextUsage`
  (`UPDATE … SET context_usage`) does. It is not activity, so `updated_at`, order and read state stay. Archived rows are
  not read, and they are read again after unarchive. A value that cannot be read counts as absent.
- **When it is written:** when a harness report (`usageUpdated`, the turn usage of a Codex thread) or a history read
  changes the value shown, in order per task. The same value is not written again. `providerSessionID` is the task's
  conversation ID at that time, and on restore, if the task's conversation ID differs (new chat, fork, edit branch), the
  value is dropped.
- **Claude Code history:** from the end (from 1 MiB) of `projects/<folder>/<session>.jsonl`, which is already read when
  a detached task opens or is followed, it additionally uses only the main chain's last response `message.usage`,
  `message.model` and `timestamp`. The context window is looked up in the optional field `claudeContextWindows` of
  `model-catalogs.json` (model name → the `rawMaxTokens` that `get_context_usage` reported; earlier builds ignore it).
  Under a limit in the environment `rawMaxTokens` is that limit, so such a report (`autocompactSource: "env"`) is not
  kept there, and a task's own context limit caps the window looked up for it.
- **Codex rollout:** from the end (from 1 MiB up to 8 MiB) of the `path` that the detached task's `thread/read`
  reported, it reads only the `info` of the last `event_msg` `token_count`. It does not search Codex folders to find the
  rollout, and does not read Codex's SQLite or settings.
- Native history, rollouts, CLI settings and credentials are not copied, moved or modified, and reading alone causes no
  model turn, attach, resume or authentication change.

## Following the session list

Yardlet keeps its task list up to date with the conversations Codex and Claude Code hold, the way the Codex app shows
every thread in `~/.codex` without an import. Import ("Importing conversations from other apps" above) adds only what
the person chose, once; following adds and updates the rest, read-only (`SessionListFollow`,
`AppModel.followSessionLists`). There is no control, menu or shortcut, and the import sheet stays as it is.

- **Sources (read only):**
  - Claude: the same Claude app session files as import (`ClaudeDesktopSessionCatalog`, with the same 4 MiB per file,
    2,000 files and links excluded), read against the history of the Claude account the import sheet chooses by default
    (the new-task account, or else the first account, `ProviderConnectionStore.defaultImportChoice`). Both open and
    archived sessions, but only those whose `cliSessionId` history is in that account's
    `projects/<folder name>/<id>.jsonl` (`followedConversations`). If one session has files under several orgs or
    accounts, it counts as open if any of them is open, and as the one open file with the most recent activity. A session
    that moved to a new conversation keeps the IDs of those it left (`priorCliSessionIds`); each of those counts as
    archived, from when the session left it (`priorCliSessionLeftAt`), unless another session is on it now, so the task
    it came in as does not stay listed beside the current one under the same name. The only
    title followed is the Claude app's own `title` (without it the title is not followed, and on import the name still
    comes from the history).
  - Codex: `thread/list` on the App Server of the default Codex sign-in, as in the import sheet (the same `sourceKinds`;
    exec, subAgent, threads with a parent and ephemeral threads dropped from the response; at most 20 pages of 100),
    once with `archived: false` and once with `archived: true`. Like every `thread/list` Yardlet sends, and as the Codex
    app lists threads, it asks for the App Server's state database only (`useStateDbOnly`); without it the App Server
    reads every listed thread's rollout file again, which took it about 35 seconds of CPU for 900 threads. The
    parameters of YHP `yardlet.codex.history.interactive` have an optional field `archived` (without it, open threads,
    so older peers stay compatible). A thread in both lists counts as open. If the archived list cannot be read, archiving is not followed.
    If the Codex side cannot be read (not installed, App Server failure), that round follows only Claude. Starting the
    App Server is the same as for the import sheet, with no model turn or authentication change.
  - Last activity: for Claude, the app's `lastActivityAt` (or else the history file's modification time, as in import).
    For Codex, the thread's `recencyAt` (when the person last worked in that thread, the order of the Codex app's list,
    a Thread field of the 0.163 App Server), or else `updatedAt`, which also moves when only thread settings are
    applied. `CodexThreadSummary.recencyAt` and the optional field `recencyAt` in the YHP summary carry it, and the
    import sheet uses the same last activity for Codex conversations.
- **When:** once after the index is restored, and when the app becomes active. One at a time, and only when at least 10
  minutes passed between starts (`SessionListFollow.Schedule`). Activations before the restore do not count. It does not
  run in visual fixtures.
- **New conversations:** a conversation open in its source with no row in Yardlet's index is added through the import
  path (`importConversations`: detached, no runtime, not selected, with `ConversationImportPlacement` and
  `ChatWorkspaces` giving chat folders no project, including the Claude app's scratch workspaces, worktrees going to the
  repository's project, and parent links through `linkImportedConversations`). The account is the default account above
  for Claude and the default sign-in for Codex. Nothing is added if no runtime is selected for the harness. The
  following are not added:
  - Conversations archived in the source.
  - Conversations whose folder is inside a temporary folder: `NSTemporaryDirectory()`, `/private/var/folders`,
    `/var/folders`, `/tmp` and `/private/tmp` (compared with links resolved).
  - Conversations whose harness and provider session ID (compared in lower case) have a row in the index in any state
    (listed, archived (1), deleted or discarded (2)) under any account or storage scope
    (`SessionRepository.indexedProviderSessions`; in SQLite, every row with a `provider_session_id`, regardless of
    `archived`), and the IDs of tasks attached right now. A conversation the person archived or deleted in Yardlet does
    not come back, and when a session Yardlet created (child tasks and the like, not shown in the Claude app) later
    appears in any source list, no second task is created. Tasks of accounts that share history (Session Switch account
    folders) are followed as the same task, as below.
  - Conversations where a task in the same harness and the same folder that has no provider ID yet was created in the
    last 10 minutes, and the conversation's last activity is after that (with a 1-minute margin). The thread of a Codex
    task in the default scope shows in the list right after `thread/start`, but the task saves the ID a little later, so
    this waits for the next round.
- **Existing tasks:** the task that matches a source conversation is found with the import sheet's `existingTask` (same
  harness, `.native` and same provider ID, with the same account or an account that shares the Claude history). If it is
  open in the source:
  - Only when the source's last activity is later than the task's `updated_at` is it moved forward to that value
    (`SessionStore.moveLastActivity`, never moved back). Only the sidebar order changes.
  - The title changes only when `title_origin` is `provider` and the source's title (after normalization) differs (it
    stays `provider`, and this is not recent activity). Titles the person gave (`manual`), Yardlet's fallback titles
    (`automatic`, `provisional`) and `legacy` stay as they are. For Codex only the thread's `name` is followed (not the
    first request of an unnamed thread).
  - The folder changes only for a Claude Code task whose own folder is gone while the Claude app's session is in one
    that exists (`SessionListFollow.movedFolder`), as when the Claude app moves a session out of its scratch folder. The
    same task then continues there (`AppModel.moveClaudeTask`), in the project it was in; if that project's folder was
    the one that is gone, and no project has the new one, the project takes the new folder and keeps its name. It does
    not take a linked Git worktree, a chat's folder or a folder inside a temporary folder, which may not last. A hidden
    project keeps its folder, so that later tasks in the new one are not hidden with it, and so does a project whose
    folder still places another task, by that task's own folder or its worktree's repository. The folder that is gone is
    never one of the task's additional roots, also when its project keeps it (`SessionRecord.relocateWorkspace`). A task
    in no project goes to the project that has the new folder, and one moved to Chats stays there, also when the person
    moves it while this runs. It waits while the task works, or holds unsaved file edits or comments on changes. An
    attached runtime that is idle is let go first, so the next message starts in the new folder. A task whose folder is
    there is never moved.
    `AppModel.refreshTaskFolder` makes the same check when a task with a missing folder is opened, without waiting for
    the next round.
  - The provider session ID, storage scope, account binding, draft, read state, pin and parent link do not change, nor
    the project and additional roots other than by that move.
- **Archive:** a task the source archived that is listed in Yardlet is archived in Yardlet's index (`archived = 1`,
  `provider_archived = 1`, since the source has it archived; restoring a Codex task unarchives its thread, "Archive and
  unarchive" above). It is skipped (and looked at again the next round) in these cases: running or waiting for
  approval, attached to a runtime, running a shell command, a non-empty draft (text, attachments, an edit, diff
  comments), queued messages, visible (selected, split view), being moved, switching accounts or being unarchived,
  pinned, Yardlet's last activity later than the source's (the person continued in Yardlet) and unarchived by the person
  in Yardlet (below). The conditions are checked twice: when planning and right before archiving.
  - What archiving deletes: the draft (`composerDrafts.remove`), the queue (`followUps.discard`), the conversation and
    Codex timeline caches, pending requests, search positions, snapshots and the in-memory context usage ("Archive and
    unarchive" above). Because of the conditions above, the draft and queue reach this path only when empty, and the
    rest are caches reread from the native source. It archives the index row alone (`archiveFollowingSource`), not
    through `archiveTask`, so it sends no `thread/archive` (Codex has the thread archived already) and does not clean
    up Yardlet worktrees either. Attached tasks are not archived here.
  - Claude and Codex tasks unarchived in Yardlet stay in the preference `Yardlet.sessionListFollow.keptListed` (a list
    of task IDs) and are not archived again while the source still has them archived (a Claude app list, or a Codex
    list read before the thread was unarchived). When the source shows that conversation as open again, the task
    leaves this list, and later archiving in the source is followed again. IDs of tasks no longer in the list are
    removed every round.
  - A task archived in Yardlet is not unarchived even if it is open in the source (the person chose that in Yardlet).
- **What it does not touch:** it does not write to Claude app files, Claude Code history, Codex rollouts or threads (no
  `thread/archive`, `thread/unarchive`, `thread/name/set`, `thread/resume`, `thread/read` or `turn/start`, only
  `thread/list`). There is no model turn, runtime attach, credential copy or account change. What changes is Yardlet's
  index rows (new rows, `updated_at`, provider titles, `archived` and `provider_archived`, and the folder, project and
  worktree columns of a task that follows its session out of a missing folder), the projects that import creates, the
  folder of a project that such a task was in, and the one preference above.

## Cloud sessions

The sidebar lists only tasks with local history. A cloud session runs on the provider's machines and has no local
history, so it has no row in Yardlet's index and no section of its own in the sidebar. Codex Cloud tasks, Claude Code
cloud sessions and the threads of Codex's newer cloud service stay in each agent's own app or web page; Codex CLI
0.175.0 removed `codex cloud`, the only command-line listing of Codex Cloud tasks. The Codex tasks a person's dots
started list in the dots' details ([PERSONAL_AGENTS.md](PERSONAL_AGENTS.md), "Details").

## Index of tasks that touched a file

To show, from a file, the tasks that touched it, Yardlet keeps the files each task read and edited separately, in its
own folder. Provider history is only read, and the formats of harness settings and history and of the session index
(`session-index.sqlite3`) do not change.

- **Location:** `~/.yardlet/file-activity/<task UUID>.json`, one file per task (`FileTouchRepository`). The format is
  `FileTouches` JSON: for each file path, the last edit and the last read (time, call ID), calls whose results have not
  been read yet (up to 256), and how far the Claude Code history has been read (provider session ID, device, inode, end
  byte of the last fully read line, path under `projects`).
- **When it is built:** when the person looks at a file in the review view or the files pane. Only tasks that
  worked in that file's repository and are not archived are read.
  - Claude Code tasks follow the same rules as reading the conversation (the provider ID stored on the task, the one
    file with that ID under `projects` in that account's config folder, following only one link): the history is read
    from the start the first time it is asked, and after that only the appended bytes are read if the same file (device,
    inode) has not shrunk. A changed or shrunk file, or a different provider ID, is read again from the start. A last
    line still being written is read next time. Only lines containing `"type":"tool_use"` and the result lines of open
    calls are parsed (`ClaudeFileTouchScanner`).
  - For Codex and other harness tasks, Yardlet adds the conversation it holds in memory at the time (file changes and
    command reads of Codex threads, file changes of other harnesses). Codex rollouts are not read.
  - For a task that several harnesses worked in, the edits every harness left in the conversation Yardlet holds count
    beside what is read for the harness in use. What the index already held stays when Claude Code's history is read
    from the start, and when the task leaves Codex, the files of the loaded Codex turns are added
    (`FileTaskIndex.record`), because the conversation Yardlet keeps of them holds only messages.
- **Size:** an index file holds paths, times and call IDs, not file contents, and grows with the number of file paths.
- **How to remove it:** the whole folder can be deleted. The next time a file is viewed, the entries of Claude Code
  tasks are rebuilt from history, and those of other tasks are collected again from what Yardlet reads after that.
  Deleting a task deletes its file too (`FileTaskIndex.remove`), and archiving keeps it. Removing the app removes it
  together with the Yardlet folder.
- **Matching:** the same file in a worktree and in the original repository is matched by the repository's main folder
  and the relative path inside it (`FileRepositoryResolver`: the task's `origin_workspace_path`, the
  `.claude/worktrees/<name>` convention, `commondir` in the `.git` file). It reads only names on disk and two small Git
  files, and runs no Git commands.
- **On open:** clicking a related task reads more of the earlier part, with the same reads as scrolling up in that
  task's conversation (`readEarlierClaudeHistory`, `loadMoreCodexTurns`), until the call is included (up to 256 times),
  then goes to the turn that contains the call. A call of another harness beside Codex's thread also needs the thread's
  turns back to its time (`ChainedConversation.isOlder`). Nothing is sent, attached or resumed.

## What stays with the provider

- Yardlet does not write titles, archive state or projects back to Claude app files, Claude Code history or Codex
  threads; importing and following the session list only read them. The exceptions are the native-side archive,
  unarchive, delete and rename that `HarnessSessionLifecycleProviding` adapters carry ("Archive and unarchive" above).
- Coordinating two clients that continue the same conversation is the provider's job. Yardlet refuses to continue a
  Claude conversation another app's live process holds, and has no such guard for Codex ("Importing conversations from
  other apps" above).
- Reading saved state starts no model turn and changes no sign-in. The authentication state of existing homes, including
  the dedicated Codex home of `.yardlet` tasks, is kept as it is.
