# Files pane and editing

The Files pane lists changed files for the active task above the workspace folder tree, edits text and Markdown files
in place, merges concurrent edits from disk with a three-way merge, and opens files in installed external editors.

## List and read boundaries

- **Changed in this task**: appears first above the workspace tree when the task has edited or added files, showing
  line counts or new-file markers; the workspace folder tree sits below with collapsible folders and search.
- **Editable versus preview-only**: text, code, JSON, YAML, CSV, TSV and Markdown files up to the editable byte limit
  can be edited in place. Images, PDFs, movies and audio open in preview-only views. Other binary files open in their
  default external app.
- **Outside the workspace**: files outside the task workspace open read-only, except files inside the Notes folder,
  Yardlet's chat workspace folder (`Documents/Yardlet`), Yardlet's bot definition and working folders (`bots/` and
  `bot-work/` inside `~/.yardlet`), and valid Hermes personal agent memory files (`SOUL.md`, `memories/USER.md`,
  `memories/MEMORY.md` under `profiles/<profile>/`) (`WorkspaceFileEditPolicy`).

## Auto-save and manual save

- **Auto-save (on by default)**: edits save automatically 1 second after typing pauses, when switching files, tabs or
  windows, and before sending a message in that task. Files opened only for reading are never written, and saves whose
  bytes match disk are skipped so file watchers and dev servers are not woken unnecessarily. `⌘S` stays available,
  `"Saved"` appears beside the filename, and `⌘Z` undo history stays intact across saves.
- **Auto-save toggle**: a checkable **Auto-Save** item in the file's `⋯` menu (`YardletFilesAutoSave`) controls
  workspace files on this computer and does not affect Notes. It is not duplicated in Settings.
- **When auto-save is off**: `"Save"` and `"Revert"` appear beside the filename. Sending a message while files in the
  task have unsaved edits shows an unsaved-files bar above the composer with **Save and Send**, **Send Anyway** and
  **Cancel** so the agent does not read stale disk contents.

## Three-way merge and conflict resolution

Before saving, `WorkspaceFilesState` checks the file digest against the last-read base snapshot. When disk contents
differ, `FileThreeWayMerge` (`Domain/FileThreeWayMerge.swift`) compares `base`, `mine` and `disk` while preserving
CRLF or LF line endings:

- **Non-overlapping changes**: auto-merged cleanly and saved without interrupting the person or blocking agent writes.
- **Overlapping conflicts, external deletion or write errors**: saving pauses, the local draft stays persisted across
  app restarts, and a single conflict view lets the person choose **Keep mine**, **Keep <agent>'s** (or **Keep what's
  on disk** when the author is unknown) or **Keep both** per overlapping hunk, plus **Compare all** to open the diff
  pane. Repeated disk writes update the same conflict view in place.
- **Remote computers**: follow the same draft and three-way merge flow; edits made while disconnected stay on this
  device and flush through the merge check on reconnect.

## Markdown live editing

Markdown files up to 1 MiB edit in place using the shared `NoteTextView` and `NoteStyler` engine
(`WorkspaceMarkdownEditor`). Because styling attributes are applied directly over the raw text storage without
re-serializing the document, untouched lines remain byte-for-byte unchanged. Tables, display math (`$$...$$`),
Mermaid blocks and HTML blocks render inline and switch back to Markdown source when clicked. A **View / Source**
toggle switches between live editing and source view, and Markdown files over 1 MiB open directly in Source mode.

## External editors and side-panel tab strip

- **External editors**: `MacExternalEditors` discovers installed editors (Visual Studio Code, Cursor, Zed, Xcode,
  Windsurf, Sublime Text and others) and orders them most-recently-used first (`YardletExternalEditorMRU`) in the
  file's `⋯` and context menus, validating launch targets before opening.
- **Side-panel tab bar**: in the new design, the active tab shows its icon, title and close button inside a lifted
  capsule while inactive tabs show icons (or titles when space allows). Task and side-chat tabs offer **Open in Window
  Tab** alongside **Close** on the right, while other side-panel tabs keep **Expand panel / Restore split view**
  alongside **Close**.
