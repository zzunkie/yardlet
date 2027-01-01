# File rewind

Rewinding a turn puts the files it changed back the way they were when the turn started. It changes files only: the
conversation keeps every turn. Editing the last message and sending it again stays a separate action.

The engine lives in `Sources/NativeHarnessClient/Rewind/` and builds on macOS, Windows and Linux. It records turns and
offers a rewind only while the new design is on (`NewDesign.isOn`); with the new design off nothing is recorded, nothing
is written and no screen changes.

## Which rewind a task uses

- A harness that rewinds files itself and lets Yardlet ask for it uses its own rewind. Today that is Claude Code, through
  `HarnessFileRewinding`. Its rewind has no per-file choice (`FileRewindRoute.harness`, `supportsFileSelection` false).
  Files the harness cannot rewind, such as files changed only by a shell command, are found by comparing its list with
  the turn's own record (`FileRewindCenter.harnessUnsupportedFiles`) and listed as skipped.
- Every other harness uses Yardlet's snapshots (`FileRewindRoute.snapshot`), where the person can leave files out.

Yardlet records every turn the same way whichever route the harness takes, so the changed files of a turn include
files a shell command or a harness that sends no diffs (Cursor, Muse) changed.

## What a turn records

When a turn's message is submitted, or the harness starts a turn of its own, `FileRewindCenter.turnStarted` notes the
time and returns at once; the capture runs in the background and never holds the message back. A submission that never
reaches the harness (the message is held, the task cannot attach, the plan limit or sign-in stops it, a continuation
does not start, the runtime is let go while idle) cancels the turn without a record, and a new submission replaces a turn
left open by an earlier one. `TurnSnapshotEngine` then:

1. Asks Git for the repository root and the file list (`git --no-optional-locks ls-files --cached --others
   --exclude-standard`, with the file system monitor off), reading only. Files Git ignores are never listed. A folder
   outside Git gets no rewind point.
2. Copies each listed regular file into the snapshot store, keyed by its SHA-256, unless the file's size and
   modification time match what an earlier capture of the same repository saw. On APFS the copy is a clone. On Windows a
   file is read once, and a copy is written only when its contents are new.
3. Leaves out symbolic links and Windows junctions, anything under a linked folder, new (untracked) files over 2 MiB and
   tracked files over 16 MiB. When such a file changes during the turn it is listed as skipped rather than rewound.
4. Takes a file for deleted only when the system says it isn't there. A file that can't be read, such as one another
   program holds on Windows, is listed as skipped when it changed. On Windows a file that is only online (OneDrive) is
   never fetched, and a folder on the network, or on a disk that is asleep, gets no rewind point.

The turn is marked ineligible and gets no rewind point when any listed file was modified after the turn started before
the capture read it, an untracked file disappeared before it was read, a tracked file is missing from a folder changed
after the turn started, the harness reported a tool, command or file change before the capture finished, or the capture
ran past its budget. For Codex, only items of the running turn count: the center remembers the last finished Codex
turn when the turn starts, so that turn's completed commands are not read as activity of the new one. A rewind point is offered only for a turn when it and every later turn of the task are eligible.

When the turn ends, the engine captures the same files again and keeps only the differences: for each changed path,
its state before and after the turn. A name that changed only in letter case is one file, not one deleted and one made.
A file that Git didn't list before and that is older than the turn is left out, since it may only have stopped being
ignored. On Windows, where copying keeps a file's time, such a file is recorded when it was made during the turn, and
listed as skipped when it has the contents of a file that is gone, which is then a file that was moved. Turns of other tasks that ran at the same time in the same folder or repository,
including a sibling folder of the same repository, are noted on both records.

## Preview, rewind and reapply

`previewRewind(taskID:from:)` covers the chosen turn and every later turn of the task, like a harness's own rewind
to a message. Each file entry says whether the file is restored, recreated or removed, carries a fingerprint
(existence, size, content hash and executable bit) taken at preview time, and says whether it is selected by default:

- A file whose current content differs from what the task's last turn left, or that someone changed between two of
  these turns, is unselected with `changedAfterward`.
- A file a turn changed while another task worked in the same folder is unselected with `anotherTaskRanAlongside`,
  since the engine cannot tell which task changed it.

Skipped entries (links, paths outside the workspace, oversized files, files that can't be read, files the harness cannot
rewind) are listed separately and never touched. The preview compares the hash of each kept copy it would write; a copy
that doesn't match is deleted from the store and its file listed as skipped.

`apply(_:selecting:)` first checks every selected path against its preview fingerprint and against the link and
containment rules, then copies the files' current content into the store. If any path changed since the preview, it
writes nothing and throws `FileRewindError.changedSincePreview` with the paths; the preview cannot be used again. Only
then does it write, and only after three more things hold: every kept copy still has its hash, no file is held by another
program (Windows), and the reapply record is saved (`FileRewindError.recordNotSaved` otherwise). Files are removed first
and written afterwards, and a file that is also written under another letter case is never removed. Restored files are
replaced atomically with their executable bit; on Windows they keep their marks (hidden, read-only), access list and
streams. Removed files are deleted along with folders that become empty inside the workspace (never the workspace itself
or a link).

A failed write puts back the files already written, trying again for a moment when one is held.
`FileRewindError.writeFailed` names the file that failed and those that could not be put back. These keep a reapply
record of their own, and the agent hears of them like of any rewound file.

The state taken just before a rewind is kept as a reapply record, saved before the first file changes. The rewound files' changes move from the turn
records into it, so a later preview of an earlier turn compares against what is on disk now; `previewReapply(taskID:recordID:)`
and `apply` put the rewound files back with the same checks and return the changes to their turns.

Paths are checked with `PathRules`: a path may not name `.git` or a Windows alias of it (`.git.`, `.git `, `GIT~1`) or a
device name, and the deepest folder that exists on the way to it must resolve inside the workspace, compared the way the
platform compares paths.

## Telling the conversation and the agent

`FileRewindNotice` gives the one-line conversation record ("Reverted 3 files", "Reapplied 1 file"). The center keeps
the notices of a task until a message carrying them reaches the agent. `nextTurnContext(for:)` gives them as a
`<yardlet-context source="file-rewind" sections="files">` envelope without removing them, and the send, steer and
queue paths attach it alongside unread task calls only when the message goes to the harness; after a successful send
`noteNextTurnContextDelivered` drops the notices it carried. A failed or held send keeps them, and the envelope never
appears in the composer or the person's message: the Codex message and the transcript drop a leading
`file-rewind` envelope the same way they drop a `calls` one.

## On screen

Every harness shows the same button, named the same, in the same two places: **Rewind…** in the changed-files card at
the end of the conversation and in the Changes pane's scope bar (`Views/Rewind/`, `DiffDesignScopeBar`). Both read
`FileRewindCenter.state(of:)`, so a turn whose files a harness never reported (Cursor, Muse, a shell command) still gets
its card from the turn record. The button is hidden while the task runs or waits for approval, and whenever the task's
latest turn has no rewind point or no changes left (outside Git, too large, capture unfinished or out of budget).

The card lists the latest turn's files with their added and removed lines (`TurnSnapshotEngine.lineCounts`, computed
off the main thread for text files up to 1 MiB and 5,000 lines) and opens the Changes pane. Below it, each rewind since
that turn leaves one line ("Reverted 2 files") with **Reapply** while its reapply record exists; a reapply leaves
"Reapplied 2 files" for the rest of the session. A new turn's record replaces the card and the lines.

Pressing either button always opens the preview first (`FileRewindReviewSheet`):

- On Yardlet's snapshot route each file has a checkbox and says whether it was modified, added or deleted. Files with
  an `unselectedReason` start unchecked with the reason shown, and the confirm button stays off with nothing checked.
- On a harness's own route the list has no checkboxes, since the harness rewinds all or nothing; files it cannot
  rewind are listed below it. Yardlet reads the listed files before and after the harness's rewind and keeps the
  difference as a reapply record, so **Reapply** works the same way on both routes.
- Skipped files are listed below with their reason. On Windows a file that couldn't be read, because another program
  holds it or it is only online, says so (`RewindSkipReason.outOfReach`). When the apply finds files changed since the preview, the sheet
  stays open, names them, and offers **Review again**; nothing was written.

On Windows the card stands above the composer (`WinUI/FileRewindCard`) and the preview is a dialog (`FileRewindDialog`).
The card shows only its title and buttons where its files would take more than 40 % of the pane. The dialog starts on
Cancel, can't be closed while it writes, and offers **Review again** after every refusal. Long lists are drawn 200 files
at a time. Tasks of a paired computer, and side chats and panels, keep **Restore files…** for Claude Code.

Rewinding never touches the conversation. The notices reach the agent with the next message as described above.

## Storage and limits

Snapshots live in `rewind-snapshots/` inside Yardlet's data folder (`~/.yardlet/` on the Mac): content files under
`blobs/`, turn and reapply records under `tasks/<task ID>/`, and one file per repository under `workspaces/` with the
size, time and hash of each file last seen. Nothing is written inside the project, its `.git` folder or its index.
Deleting a task deletes its records, the repository files no other task still uses, and, as soon as no capture is
running, the content nothing names any more; removing Yardlet's data folder removes everything.
Records past the limits below go after a turn, at most once an hour, and a minute after a start, so they also go when
no turn is recorded any more.

`FileRewindLimits` holds the limits in one place:

| Limit | Default |
| --- | --- |
| New untracked file | 2 MiB |
| Tracked file | 16 MiB |
| Files in a repository | 60,000 |
| Total captured bytes | 2 GiB |
| Capture budget | 20 seconds |
| Retention since last use | 7 days |
| Store size | 4 GiB, oldest-used records first |

Clean-up runs when no capture is in progress, at most once an hour. It drops records and repository files unused for
the retention period, then the oldest-used ones until the store fits, and removes content no record, running capture
or open preview still names. A record that can't be read at that moment is kept, and so is all content until the next
clean-up; only one that can't be decoded is deleted. Dropping a turn also drops the task's earlier turns, so what remains of a task is always
its latest turns in an unbroken run.

These defaults come from capturing copies of the Yardlet repository on an Apple silicon Mac, in a debug build while
other builds were running:

| Repository | First capture | Next captures | End of turn | Store |
| --- | --- | --- | --- | --- |
| 4,015 files, 60 MiB | 2.6 s | 0.16–0.39 s | 0.40–0.46 s | 60 MiB |
| 40,150 files, 600 MiB | 26 s | 1.7–2.8 s | 1.6–1.7 s | 61 MiB |

The larger repository repeats the smaller one ten times, so its store shows the content deduplicated; a repository of
distinct files stores about its own size. A first capture that runs past the budget leaves the turn without a rewind
point but keeps what it copied, so the next turn's capture is incremental.

On Windows each file in the store costs more than on a Mac. Measured on one PC with files of 4 KB (release build): a
first capture of 3,000 files ran past the 20 seconds when each was copied and the copy read again.
Reading each file once and writing one copy takes about 2.4 ms a file, so some 8,000 new files fit in the budget; later
captures take about 0.4 ms a file. The copies aren't flushed to the disk, which would cost more than the hash check
before a rewind that finds a copy a power cut spoiled.
