# Engine portability

Yardlet has an app for macOS and one for Windows. The engine is kept in cross-platform Swift, and each platform gets
its own screens. The engine builds on its own on macOS, Linux and Windows. On Linux it is also a headless host, `yardlet
host`, which serves the computer's tasks to the other apps over the remote (docs/LINUX_HOST.md). The Windows app is the
engine with WinUI 3 screens: "The Windows app" below says how it is built, part by part, and what it does not have is
listed at the end of that section. What a person needs to know of it (what it does, where it keeps data, its keys and
how it differs from the Mac) is in [WINDOWS_APP](WINDOWS_APP.md). For dependencies and Foundation behavior on Windows,
what was checked in the official source or a build is marked "confirmed"; the rest is "not confirmed".

## Engine and platform layers

- **Engine:** every Swift file of the `NativeHarnessClient` target and of `YardletAgentTools` (the library the app
  shares with the Yardlet MCP server, `yardlet-mcp`), except the screen and platform layers below. New folders count as
  engine by default.
- **Screen and platform layers (outside the check):** `Views/`, `WinUI/` (the Windows app's screens), `Browser/` (the
  WebKit preview), `Development/` (visual fixtures and QA), `Platform/` and `NativeHarnessClientApp.swift`.
- Engine code names the platform's parts directly, and each platform defines them under the same names in its own
  folder: `Platform/macOS/` for the Mac app, `Platform/Windows/` for the Windows app, `Platform/Linux/` for the Linux
  host, `Platform/POSIX/` for what the Mac app and the Linux host build from the same POSIX calls,
  `Platform/Terminal/` for what the Mac and Windows apps share on top of SwiftTerm, and
  `Platform/Portable/` for a build of the engine on its own and for what the Windows and Linux layers do not
  provide yet. Some parts
  are protocols the engine owns with a platform's implementation (`LocalSystemNotificationCenter` implements
  `SystemNotificationCenter`, `LiveProcessTable` implements `ProcessTableReading`); others are types or extensions the
  engine calls by name. The app's model is put together in `Platform/macOS/AppModel+Live.swift`, which hands the engine
  the Mac's browser host; the Windows app's in `Platform/Windows/AppModel+Live.swift`, and the Linux host's in
  `Platform/Linux/AppModel+Live.swift`.

## Building the engine on its own

```sh
YARDLET_ENGINE_ONLY=1 swift build --build-system native --target NativeHarnessClient --force-resolved-versions
```

With `YARDLET_ENGINE_ONLY=1`, `Package.swift` turns the app target into a library that leaves out `Views/`, `WinUI/`,
`Browser/`, `Development/`, `Platform/macOS/`, `Platform/Windows/`, `Platform/Linux/`, `Platform/POSIX/`, `Platform/Terminal/` and
`NativeHarnessClientApp.swift`, and drops the
SwiftTerm and Sparkle packages and the test target. This is the build a platform other than macOS makes, and on a Mac it checks that the engine still
stands without the screens. `--force-resolved-versions` keeps `Package.resolved` as the full build pins it; without
it, the build rewrites the file without the packages it leaves out.

`Platform/Portable/` is written in Foundation alone. Where Foundation offers nothing, its parts do nothing and report
nothing: no notifications, an empty process table, no shell, file access that refuses. It is the list of what a new
platform's layer has to provide:

| Name | What it is | In `Platform/macOS/` |
| --- | --- | --- |
| `LocalSystemNotificationCenter` | System notifications | UserNotifications |
| `LiveProcessTable` | The process table for Task Resource Usage | libproc |
| `MacConditionReader` | Disk, memory pressure and heat for the new-task notice and the session tools | `sysctlbyname`, `getloadavg` |
| `MemoryPressureWatch` | The memory saver's pressure warnings | Dispatch memory pressure source |
| `NativeProcessTree` | Ending a process Yardlet started, with what it started | `proc_listchildpids`, signals |
| `ScopedFiles` | Reading Claude's transcripts and a restore's files without following links; reading the file it opens in parts (`OpenFile`, `Files/OpenFile.swift`) is engine code | `openat` with `O_NOFOLLOW` (`Platform/POSIX/`) |
| `WorkspaceFileReplacement` | Saving a reviewed workspace file, from the Files panel and from another device (docs/REMOTE_PROTOCOL.md §15.27) | no-follow descriptors, `renameat` (`Platform/POSIX/`) |
| `FileCloning`, `Trash`, `FileTypes` | Block-sharing copies, the Trash, file types | `copyfile`, `trashItem`, UTType |
| `ShellLaunchEnvironment.userLoginShell` | The person's login shell | the user database |
| `ClaudeConversationCatalog.runningSessionIDs` | Which Claude Code sessions run elsewhere | `kill(pid, 0)`, `sysctl`; on Windows the process' creation time, which `procStart` holds as a `FILETIME` |
| `HarnessAccountBroker.antigravityCredentialState` | Whether Antigravity is signed in | Keychain |
| `AccountLoginController`, `NativeTerminalSession`, `TaskShellProcess` | The sign-in terminal, each terminal tab's shell, bash mode's shell | SwiftTerm and a PTY |
| `BrowserPreviewModel`, `ConversationRenderState` | A tab's preview page, the conversation's cached turn views | WebKit, AppKit |
| `RemoteHostPlatform.current`, `LidSleepHelper` | The phone remote's listener, interfaces, network changes and keeping the computer awake; the lid helper | Network.framework, BSD sockets, a process activity, XPC |

The phone remote itself, `RemoteControlService` (`Remote/RemoteControlService.swift`), is engine code on every
platform, with its keys behind `RemoteIdentityStoring`: the Keychain on the Mac, Credential Manager on Windows.

Notes (`Notes/`) are engine code too; the Windows app has no screen for them yet. On Windows names are compared as NTFS
does (`NoteKey`), a file keeps its line ends, byte order mark and UTF-16 (`NoteLetters`), a file in other letters isn't
opened, a file another program holds is saved once it is let go, and a file that is only in the cloud is listed by its
name without fetching it (`Platform/Portable/WindowsNoteFiles.swift`).

The Windows layer provides most of them, and the Windows app leaves the portable file of each out
(`portableFilesWindowsReplaces` in `Package.swift`): `NativeProcessTree` (`Platform/Windows/NativeProcessTree.swift`),
`RemoteHostPlatform.current` (`WindowsRemoteHost.swift`), `LocalSystemNotificationCenter`
(`WindowsNotifications.swift`), `HarnessAccountBroker.antigravityCredentialState` (`WindowsAccounts.swift`),
`ScopedFiles` (`WindowsScopedFiles.swift`), `WorkspaceFileReplacement` (`WindowsWorkspaceFileReplacement.swift`),
`NativeTerminalSession` (`WindowsTerminalSession.swift`), `TaskShellProcess` (`WindowsTaskShell.swift`) and
`ShellLaunchEnvironment.userLoginShell` (`WindowsShell.swift`), and others the list in `Package.swift` names, such as
the Recycle Bin, links in account folders, launch at login and the running Claude Code sessions. `LiveProcessTable` is
there too (`Platform/Windows/WindowsProcessTable.swift`): Toolhelp for the processes, `GetProcessTimes` and the private
working set for what they use, `GetExtendedTcpTable` for the ports they listen
on. Windows does not give a process whose parent ended to another one, so such a process counts as a child of the one Yardlet
started if it is in its job object. The variables of a process are read from its memory, and only for processes Yardlet
started: another app's memory is never opened. The memory saver uses the table to keep the runtime of a task whose server
is still running.

`Platform/POSIX/` holds `ScopedFiles` and `WorkspaceFileReplacement`, written once on the calls Darwin and Glibc share,
so the Linux host reads Claude Code's transcripts and saves a reviewed file with the Mac's own code. A read opens the
root as it is, a link included, then each name beneath it with `O_NOFOLLOW` through the descriptor of the folder above
it, and refuses a pipe or device before reading it. A save walks to the file's folder the same way from a root that is
not a link, and only while the file still holds the reviewed bytes puts a new file written beside it in its place with
`renameat`. As with an editor's save, the file is then modified at the time of the save. The two systems differ only
in what a save keeps beyond the bytes: on the Mac everything `fcopyfile` copies as metadata (permissions, owner, flags,
ACL and extended attributes, but not the old times) and the creation date, on Linux the file's permissions. With
`NativeProcessTree` (`Platform/Linux/NativeProcessTree.swift`) and `RemoteHostPlatform.current`
(`Platform/Linux/LinuxRemoteHost.swift`), the Linux host leaves
`PortableProcesses.swift`, `PortableRemoteHost.swift`, `PortableScopedFiles.swift`, `PortableFileLinks.swift` and
`PortableWorkspaceFileReplacement.swift` out (`portableFilesLinuxReplaces`). The Windows app and the engine-only build
leave `Platform/POSIX/` out.

`Platform/Portable/PortableFoundation.swift` also holds the few names Foundation outside Apple's platforms lacks
(`InlinePresentationIntent`, Combine's `ObservableObject` and `Published`, `autoreleasepool`), and
`URLSession.bytes(for:)`, which there streams a response's body through a delegate and refuses redirects, as the app's
own sessions do.

**Foundation outside Apple's platforms.** Where the engine uses something only Apple's Foundation has, it keeps that
under `#if canImport(Darwin)` and says the same thing another way elsewhere: `L10n` takes plain string keys,
`RelativeTime` uses `Date.RelativeFormatStyle`, `NSNumber` tells JSON booleans and fractions apart by `objCType`
(`Domain/JSONNumberKind.swift`), Gmail's charsets go through `String.Encoding(ianaName:)`. Files that use `URLSession` import
`FoundationNetworking` when it exists, and files that use `@Observable` import `Observation`.

**Cryptography.** The engine and the phone remote import `Crypto` from swift-crypto, which has CryptoKit's API: on
macOS it re-exports CryptoKit and adds nothing to the app; elsewhere it builds BoringSSL.

**The phone remote off macOS.** Its direct-path listener on the Mac (`RemoteSecureListener` on Network.framework) is
left out of a build on another platform. Windows has its own, `RemoteWinsockListener` (`#if os(Windows)`): Winsock on
every interface, one thread serving every socket with `WSAPoll`, and DNS-SD from Windows itself (`DnsServiceRegister`,
Windows 10 1903 and later) for the Bonjour advertisement. Its sockets are made non-inheritable: Winsock's are
inheritable, and a harness Yardlet started while the remote was on held the listening socket open after the remote was
turned off (seen on the CI runner). Winsock hands it bytes, so it speaks the WebSocket with
`RemoteWebSocket`, which builds everywhere and which the Mac tests: the opening request read up to 8 KB and answered
only for a WebSocket upgrade without Origin, and the phone's frames read back into whole messages, so the Windows
listener needs none of the piece joining below. The Mac's listener shares its Origin rule, its accepted header and how
a phone's address names its path (`RemoteAddressSelection.path(ofPeer:)`). Elsewhere the remote serves the relay
alone (`RemoteHostPlatform.current` in `Platform/Portable/`). `RemoteAddressSelection` builds everywhere: it reads an
address with `inet_pton`; the Mac lists its interfaces with `getifaddrs`, Windows with `GetAdaptersAddresses` and
watches them with IP Helper's change notifications, and both look up the MagicDNS name. The rest of `YardletRemote`
builds: its random bytes fall back to `SystemRandomNumberGenerator`, its free-space check to
`attributesOfFileSystem`, and `RemoteHandshakeAdmission.host(of:)` exists only with Network.framework. Foundation there hands a
WebSocket frame over in the pieces libcurl reads it in, each as a message of its own (`WebSocketURLProtocol` drops
`curl_ws_meta`'s `bytesleft`), so the remote's sockets join a piece that does not read (a Noise frame that does not
decrypt, a relay message that is not JSON) to the next one before reading it again, up to the frame's limit
(`RemoteFramePieces`); with Apple's Foundation, and on Windows with the socket below, a frame that does not read is
refused at once.

The remote's own connections (the relay, and a host it dials) do not use Foundation's WebSocket on Linux or Windows.
Windows' is `RemoteWinHTTPWebSocket.swift`, on WinHTTP's asynchronous WebSocket calls loaded from `winhttp.dll` (Swift's
WinSDK module has no `winhttp.h`). Foundation's kept a whole Windows process awake for as long as one was open: a quiet
`URLSessionWebSocketTask` in a program of its own took 77% of a core and 26,000 control calls a second, and none once it
ended, so Yardlet did that whenever the phone remote was on. The WinHTTP one takes nothing while it is quiet
(`WindowsWebSocketTests`). It follows no redirect and keeps no cookies. An encrypted address on the internet goes the way
Windows' proxy settings name (`WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY`); this computer, the local network, a tailnet and every
`ws://` address are reached directly. When the proxy can't be reached, asks for a sign-in or refuses, the socket tries once
without it. A proxy that asked for a sign-in is named when that fails too (`ProxySignIn`).
It does so too when Windows hasn't found out within a third of the time it has, at most 5 seconds, which proxy
to use: a silent configuration script keeps WinHTTP waiting for 32 seconds. That search is Windows' own, goes on after
the socket gave up, and its answer is kept for the next one. WinHTTP calls back on its own
threads, where the socket only copies what it was told onto its queue; each open handle holds the socket until WinHTTP
says that handle is closing, which is also when the buffers it was given may go. The Hermes and Dots sockets go the
same way on Windows (`RemoteRequestWebSocket`, `YardletRemote/RemoteRequestWebSocket.swift`) and use Foundation's
elsewhere.

**Where it is built.** On Linux in the `swift:6.4-bookworm` image, in GitHub Actions:
`.github/workflows/linux-engine.yml` makes the build in that image, pinned by digest, for the same pull requests and
`main` as the Windows build below, as a check to read. It catches a name only Darwin has (`memmem`, for one, which
Glibc's module leaves out). On a Mac, a folder on the desktop cannot be mounted into Docker,
so the sources go in as an archive:

```sh
tar --exclude ./.build --exclude ./.git --exclude ./docs -cf - . | docker run -i --rm swift:6.4-bookworm bash -c \
  'mkdir /src && tar -xf - -C /src && cd /src && YARDLET_ENGINE_ONLY=1 swift build --target NativeHarnessClient'
```

On Windows (x64, Swift 6.4.1 from swift.org's installer) in GitHub Actions:
`.github/workflows/windows-engine.yml` makes the same build for pull requests, `main` and `windows-*` branches when
the engine, the Windows layer, the targets beside them or `Windows/` change (pull requests that change only localization
catalogs wait for `main`, and a `windows-*` branch's pull request does not build a second time); a commit a pull
request's run built is not built again when it lands on `main`.
It is a check to read, not a required one. A run's logs need a GitHub sign-in, so a failed run also reports its
compiler errors in the check run's annotations, which the API gives without one. The macOS engine-only build cannot
stand in for it: Apple's platforms have names the others lack (Combine's `objectWillChange`, for one).

**Why one target per platform.** A separate engine library would need every declaration the screens and tests use
opened with the `package` access level, a change to nearly every engine file. Choosing the platform's folder in
`Package.swift` keeps one module on each platform, so engine code and `@testable import` stay as they are.

## The Windows app

On Windows, without `YARDLET_ENGINE_ONLY`, `Package.swift` makes the app target the Windows app: the engine,
`Platform/Portable/`, `Platform/Windows/` and the screens in `WinUI/`, in one module as on the Mac. As for the Linux
host, the package there leaves out the Mac's own targets: the browser host's parts and the lid helper. The Mac's build and
the engine-only builds leave `WinUI/` and `Platform/Windows/` out. When the Windows layer comes to provide one of
`Platform/Portable/`'s parts, the Windows app leaves that portable file out.

- **Assembly.** `Platform/Windows/AppModel+Live.swift` makes the model with its stores in `%LOCALAPPDATA%\Yardlet`
  and the browser host on WebView2 (`AppBrowser.shared`, [WINDOWS_BROWSER_HOST](design/WINDOWS_BROWSER_HOST.md)). Where the
  WebView2 Runtime is missing (`AppBrowser.isAvailable`), the browser's tab and settings say so and links open outside. `WinUI/YardletApp.swift` makes it once WinUI
  has started and opens `WinUI/MainWindow.swift`,
  framed as Windows 11's own apps frame their windows (`WinUI/WindowChrome.swift`): Mica behind it and a tall title
  bar of Yardlet's own that is one band with the window, as on the Mac. The sidebar and the content run to the
  window's top edge; the band's 48 points over the sidebar hold Yardlet's mark and the window's title (a remote Mac's
  window puts its connection under the title), as wide as the sidebar, or at the sidebar's usual width with the header
  moved past them while the sidebar is hidden, and over the content they hold the task's header, its harness, its state
  and its title menu, trimmed to leave them room,
  or stay empty on Home and in Settings, kept clear of Windows' caption buttons by their inset. The whole band drags
  the window (`Window.SetTitleBar`), except the header's controls, which stay clickable as passthrough regions
  (`InputNonClientPointerSource`). The band's padding takes the caption buttons' inset (`AppWindowTitleBar.RightInset`
  over the root's `RasterizationScale`) only while both are finite and the inset lies between 0 and 1,000 view
  pixels, and keeps the last one it took otherwise (`WinUI/TitleBarLayout.swift`), since XAML refuses a padding that
  is negative or not a number. The padding is set from one place, for the inset and for the sidebar shown or hidden,
  only when it changes, and not through the generated property, whose `try! put_Padding` ends the app on any refusal
  (crash dumps of a local build ended there): `XamlSetters.setPadding` calls the Border's `IBorder.put_Padding`
  (`@_spi(WinRTInternal)`), which throws, and `TitleBarPaddingApplier` keeps the last padding applied when one is
  refused, logs the refusal once with its error to the QA event log, and tries the same padding again on the next
  layout pass, never from inside its own call. Layout passes after the window closed do nothing, and a passthrough
  region whose pixels would not fit in 32 bits is left out. The
  window opens where it was closed, or where it last stood for a second when the app ended by itself, maximized if it
  was, fitted onto the work area of the monitor nearest that place so
  that a monitor unplugged since leaves it on screen, and it keeps at least the Mac's 760 by 520 at the monitor's scale
  (`WinUI/WindowPlacement.swift`, `DesktopWindowPlacement`, saved in Yardlet's preferences). A host's window keeps the
  size its last one had and lets Windows place it. Its
  colors and measures are the Mac's (`WinUI/WindowsTheme.swift`, from `ParityTheme`), light or dark as Windows is set,
  or as Settings › Appearance › Theme chooses: the Mac's preference (`YardletPreferenceKeys.appearance`) set as each
  window's requested theme, which every open window takes at once; the accent is Windows' accent color unless a color
  preset is chosen there (docs/DESIGN_SYSTEM.md), as the Mac's System accent is the Mac's (`UISettings`, its darker
  shade on light and lighter on dark, followed when it
  changes);
  pictures the app carries, such as the harnesses' marks, are read from their files (`WinUI/PackagedImage.swift`),
  since XAML does not load a `file:` URI from a folder whose path holds characters beyond ASCII. The window's sidebar
  (`WinUI/TaskSidebar.swift`) is the Mac's, 240 wide until its edge is dragged between 240 and 520, a width every
  window keeps, and hidden or shown again by its keys (`WinUI/SidebarSplitter.swift`; the edge starts below the title bar): Home and Search tasks at the top, then Pinned, Chats and Projects, each
  project under its name, which collapses it and opens its menu, listing five tasks until Show more (while a search runs, the first 50 it
  found, and the open one), and each task
  nested under the task it was started from, joined to it by the Mac's family guide, with its harness's mark, its
  title (semibold while unread, until the window shows it) and its state at the end; a collapsed family ends in the
  Mac's line counting what it hides (`SidebarFamilySummary`), which opens it again. A working task's dot fades as the
  Mac's does, all dots with one animation on Windows' compositor (`SharedMotion`), and holds still with Windows'
  animation effects off, as the Mac's does with Reduce Motion. The rings of running work (a task's header, its working
  lines, subagents) turn the same way: an arc drawn once and turned by one shared animation (`WorkingRing`), because
  `ProgressRing` draws its arc anew for every frame of the screen, for as long as a turn runs. Both, and the light over the
  live work line, also hold still while other windows cover every window of the app (looked at every two seconds, and once
  a second while covered) and while nobody can look at the PC (see "While nobody can look").
  What it lists, in what order and with what state is the
  Mac's reading (`SidebarProjection`, `SidebarTaskIndicatorProjection`), followed through Observation; a row whose
  state changes is redrawn in place and a list is filled again only when its rows change. A task's and a project's
  menus are the Mac's, with Show in File Explorer for Show in Finder, a project's New task in project on top, and the row
  menu's Hide or Show nested sessions and moves among the families (`WinUI/TaskActions.swift`, `TaskNesting`). A row dragged
  onto another goes under it, or beside it when dropped at its edge, also while the sidebar is searched, where the
  families the search hides still count; dropped on a project's name it moves there, and on
  the Projects title it makes a project (`WinUI/SidebarDrops.swift`). New project, in Move to project, names the project and its
  folders first (`WinUI/NewProjectDialog.swift`); the search narrows by titles and project
  names. The foot of the sidebar is the Mac's (`WinUI/SidebarAccountFooter.swift`): the person's name with the account
  menu (`SidebarAccountMenu`, without the lines for what only the Mac has), a gear that opens Settings, and Send
  Feedback. The note is written in `WinUI/FeedbackDialog.swift`, which an error in a conversation and a new task that
  did not start open too, as does the foot of a paired computer's window, over the Mac's form, summary and client
  (`Presentation/PrivateFeedback.swift`); Windows
  names itself in the field the relay has for the system (`Platform/Windows/WindowsFeedback.swift`). With no
  task the window opens New task, as the Mac opens its home. Above a task's conversation, its header
  (`WinUI/TaskHeader.swift`) is the Mac's: the title, which opens the task's menu, the harness, the address of a server
  the task runs, with a menu of the others where there is room (`WinUI/HeaderServers.swift`; a click shows it in the
  task's browser), and a progress ring while it works. At the header's right end, left of the window's caption buttons,
  stand Find, Session rail, Terminal and Side panel (`WinUI/HeaderPanelButtons.swift`), folded into one More menu where
  the header is narrow. WinUI's `Grid` keeps its column spacing beside a hidden part, so a row whose parts come and go
  gives the space to the parts themselves (`SidebarStyle.gap`). The side panel (`WinUI/TaskSidePanel.swift`) is the Mac's row of tabs
  (`WinUI/SidePanelStrip.swift`) at the conversation's right: Review, Files, a tab for each open file and browser page,
  the side chat, other tasks and the terminal where Settings puts it there. **+** and the New tab page
  (`WinUI/SidePanelLauncherPane.swift`) open them. The row starts below the window's title bar, where the Mac's stands
  in the header's row. A shown tab too narrow for a letter of its name leaves the name out; the hover hint tells it.
  The panel takes its room by the Mac's rule (`SidePanelRoom`, `WinUI/SidePanelFrame.swift`):
  beside the conversation, over its edge where that would get too narrow, over the whole of it in a narrower window, or
  in its place once expanded. It leaves the session
  rail its room where there is any, is dragged by the line beside it, closes when dragged past half its least width,
  and a double click gives it its first width back; the width is kept as a share for every task. A task's tabs are kept
  with its workspace (`TaskWorkspaceState`) and are there again after a restart. Review (`WinUI/DiffReviewPane.swift`)
  reads the Mac's Review
  (`GitDiffReading`: `GitDiffService` for this computer's tasks, `RemoteGitDiffReading` for a host's) through the same
  `DiffReviewReading`: what is unstaged or staged, a commit, the branch, or the task's last turn, which follows the turn
  while it runs. For a host's task the folders are asked for together, then the diff with its root, and whether there is
  a last turn only after the diff is shown. The scope, repository, commit and file chosen are kept with the task (`DiffReviewPreferences`). It lists the
  changed files with their status and added and removed lines, and the chosen file's diff below them, or beside them
  where the panel is wide: its lines numbered and tinted, scrolling sideways for long lines and drawn as they come
  into view (`WinUI/DiffLinesView.swift`). Lines are chosen by their numbers or with the arrow keys, and a comment on them
  (`WinUI/ReviewCommentCard.swift`, the plus beside a line, its menu or Enter) stands below them and goes with the next
  message as the Mac's do (`DiffComment`). One still being written, and an edit of a saved one, are kept with the task
  while the review is closed or shows another task, and after a restart (`UnsavedReviewComments`). A changed file that
  isn't UTF-8 is read in
  the older letters of the PC, as Files reads it (`Diff/DiffLetters.swift`): only the lines that aren't UTF-8, so a file
  that changed its encoding shows both sides. A Markdown file can be read rendered, its added and removed blocks marked and
  the unchanged ones folded (`MarkdownReviewDiff`, `WinUI/MarkdownReviewPage.swift`). When the file changes meanwhile the
  page stays until the new one is made, which begins at the block that was being read. What is listed can be staged,
  unstaged or, once a dialog has named the files, discarded; the service refuses when the files changed since. Git
  itself gives up at once when another Git command holds the index, such as the agent's own commit, and after about
  0.2 s when a program is reading a file it puts back; Windows refuses to delete a new file that is being read. The
  service waits up to 2 s for any of them, on the Mac for the first, and tries again only when a new look says that the
  changes are still the reviewed ones (`GitDiffService.patiently`). For *Discard changes* that means each file it has yet
  to touch: a new file that was written to, committed or ignored meanwhile is not deleted. Without any wait, too, a new
  file is deleted only while its size and time of writing are those from before the last look; when they differ, a new
  look tells whether the text is still the reviewed one. Each new file has its own 2 s, also one that nobody else may
  read; a changed file that nobody else may read can't be compared, so the discard is refused. The
  changes a Codex task reported stand folded above the diff (`WinUI/CodexChangesRow.swift`).
  Files (`WinUI/WorkspaceFilesPane.swift`) is the Mac's file panel state (`WorkspaceFilesState`, with
  `LocalWorkspaceFiles` or `RemoteWorkspaceFiles`): a search over the task's folder, every match listed
  (`WinUI/FileListView.swift` reuses its rows; in a large folder `WinUI/WorkspaceFileFinder.swift` looks away from the
  window's thread, the old rows stay until the answer is there, and Enter waits for it), and the chosen file's text, with the Mac's notes for a large or not
  UTF-8 file. Unsaved edits whose file is gone or can't be read are shown with the reason; saving them doesn't make the
  file again. Up to 10,000 lines and 1,000,000 bytes, with no line over 20,000 bytes, it can be edited
  (`WinUI/FileEditor.swift`), in a box that scrolls by itself, as WinUI draws every coloured part of such a box
  anew with each letter, and only what is in view when the box scrolls (`WinUI/EditedFileView.swift` moves the line
  numbers and the find bar's marks along, and keeps the place being read when WinUI would go to the caret); longer
  files, up to the Mac's 20 MB, are read whole, their lines drawn as they come
  into view (`WinUI/FileLinesView.swift`), but not edited, as typing would grow slow. A picture is drawn, and Markdown and tables (`WorkspaceFilePreview`,
  `WinUI/FilePreviews.swift`) as the Mac reads them, a part at a time, with their source one press away; a PDF's pages
  are drawn by Windows' own reader as they come into view (`WinUI/PDFPages.swift`), its header and menu offering the
  browser panel, where text can be selected and links followed, and film and sound play in Windows' player. What has
  no preview offers the app the file belongs to and File Explorer. A mail's attached text (`.txt`, `.log`, `.json`), table
  (`.csv`) and Markdown are drawn by the same views (`WinUI/FileContentPreview.swift`) in the thread's place, where the
  Mac uses Quick Look; Word and Excel files offer the app they belong to. In both panels a line names the tasks that edited
  or read the file (`FileTasks`, `WinUI/FileTasksRow.swift`) and opens one at that turn; how a tool wrote the
  path, its letters' case included, makes no difference (`FileRepositoryKey`). Side chat (`WinUI/SideChatPane.swift`),
  which Codex's `/side` opens too, draws the
  temporary task beside its task with the same timeline and message box (`WinUI/TaskConversationPane.swift`), without a
  rail, terminal or side panel of its own: files, pages and commands its answers name open at the task it stands beside.
  Hiding the panel or showing another tab keeps it; closing its tab ends it, as on the Mac. A host's task offers Review
  and Files only where the host does (`DesktopHostCapabilities`: `reviewReading` and
  `workspaceFiles`). While the host is not connected, each keeps what it shows, with what needs the host off, and says that
  it is available when reconnected where there is nothing to show. It reads again once the host is back, and the view
  changes only when something else is read (`WorkspaceFilesState.readAgain`). Links in a host's Markdown file open the host's files in Files, also from Review, and its pictures are read
  from the host one after another (`WinUI/HostPictures.swift`). A link to an HTML file of a host opens as a page in the
  host's own browser, with the pictures and styles beside it, read again in the tab that already shows it unless an
  agent uses that tab (`RemoteBrowserModel.openFile`); the link's menu and a link
  to one of its lines open its code in Files, whose header offers the page. A link to a folder within the task's folder
  lists its files there, as File Explorer can't open it (`RemoteFileReference.listedFolder`). What Files can't show of
  a host offers its app and File Explorer too, as do the file's menu and its links' menus: they open a copy, fetched
  first into the folder of the host's copies and marked as downloaded (`HostFileOpening`). Where a host has no Files
  panel, a file link opens such a copy at once. A program or script is only shown in File Explorer. The Mac's Task menu keys work with Ctrl for ⌘ and Alt for ⌥ wherever the focus is, a composer's
  field included, as they are read before the field (`WinUI/TaskKeys.swift`): Ctrl+N,
  Ctrl+Shift+[ and ], Ctrl+Alt+A, Ctrl+Alt+P, Ctrl+Shift+U, Ctrl+Shift+A and Ctrl+Shift+M, the Mac's Control+Shift+M
  for the model menu of the task's composer or New task's, and F2 renames the shown task as Windows renames what is
  chosen, unless the focus is in a text field. Ctrl+, opens Settings. Ctrl+F opens find in the shown task's
  conversation, in an open archived one or in the reply on Home, moves to the settings search while Settings is shown, and otherwise shows the sidebar and moves to its
  search, as Ctrl+Shift+F does everywhere. F3 and Shift+F3 go to the next and previous match. With the keyboard in an
  open file's text, all three search that file (`WinUI/FileFind.swift`), and Ctrl+H or the find row's button opens a line
  for replacing under it while the file can be edited (`WinUI/FileReplaceRow.swift`): Enter replaces the match and goes to
  the next, and Replace All is one step for Ctrl+Z. Ctrl+S saves the file the side panel shows. Typing goes on
  meanwhile: what comes during the save stays as an unsaved edit, and a Ctrl+S pressed then saves once more, also when
  another file or task is shown by then. A paired computer's answer can be lost after it has written the file: the edit
  keeps the digests of what was sent, so the file that is read next is known as our own and the edit goes on from it
  instead of being told that the file changed on disk; a save asked for before that reads the file first
  (`WorkspaceFilesState`).
  Ctrl+W closes its tab while the keyboard is in it. Ctrl+K opens the command palette. Ctrl+\, or Ctrl+B outside a
  message box, hides or shows the sidebar. Ctrl+1 returns to the conversation alone, Ctrl+2 opens or closes Review, Ctrl+3 the terminal, Ctrl+4 the browser and Ctrl+Alt+B the side
  panel. The keyboard goes to what such a key or its command in the palette opens, and on closing to what is still shown, as `TaskFocusTarget` says on the Mac.
  Alt+1 to Alt+9 open the pinned rows, the Mac's Control+1 to 9, and F1 opens Yardlet Help. A host's window takes
  the same keys, except those of the model menu, a new window and split panes, with its own tasks while one is shown,
  and Ctrl+, opens the host's settings there; F2 and Ctrl+Shift+U only where the host lets this computer change
  tasks, and F2 not while the focus is in a password field either. Ctrl+Alt keys pressed with AltGr are left to typing.
  When what has the focus is hidden, WinUI passes the focus on, often to the line that resizes the sidebar; the window
  gives it to the message box instead, trying again for a few seconds while that isn't shown yet, and looks again when it
  comes forward other than by a click if that happened behind another program.
  In an agent's question 1 to 9 choose an answer and give it the focus, Enter goes on from there and Left and Right go to
  the question before and after, and in the open model picker Left and Right step the reasoning effort, and 1 to 9
  choose a model in its list (`WinUI/QuestionKeys.swift`); both rows of numbers can be changed in Settings, as on the Mac. In a list that scrolls, Up and Down move the keyboard from row to row (`ListKeys.moveRows` in `WinUI/ListKeys.swift`), and on Home they stay in their column (`moveInScrolled`); WinUI's scroll area would take them and only scroll until its end is reached. A press that comes within a double click of a new question, page
  permission, page dialog or confirmation appearing isn't taken, as it was meant for what stood there before, and neither
  is an Enter that comes as soon after the keyboard moved to the message box, unless something was typed there first
  (`NewPlace` in `WinUI/PressOnce.swift`). The same holds in Settings for the Cancel that takes the place of Connect, for
  Allow and Decline of a device that asks to connect, for the lists of two-factor codes and of connectors used elsewhere,
  whose rows move up, for an account's Reconnect and service chips, for a schedule's Pause, for the rows that take the
  place of "Load more history", for the update button that comes up in the sidebar, for Clear and Restore default of a
  shortcut after "Try another key", for the passwords of the browser panel's list after their order changed, and for the
  window with a backup's recovery key, which is shown only once. A double click on Show more or on a folded family in the
  sidebar doesn't open the task that takes its place (`PressOnce.repeatsUnfolding`). Where a whole page takes a list's
  place, as a harness's page in Settings, the accounts opened from it and the pages of the two dialogs that add a
  connector do, nothing on it takes the pointer for as long, while the keyboard works at once (`WinUI/StillPlace.swift`);
  in the dialogs that holds for their own buttons too, which move when the dialog changes its height.
  Below the conversation is the task's composer as the Mac's
  (`WinUI/TaskComposer.swift`, `WinUI/ComposerParts.swift`): a
  rounded card at most as wide as the conversation, its text above a bottom row with the task's session controls
  (the mode or Codex's Plan indicator, the permissions, Codex's skills and the model menu, from `ComposerSessionOptionsProjection`,
  `WinUI/ComposerOptionChips.swift`; the model, its reasoning effort and speed in the Mac's
  picker, which stays open after a choice and takes what the task then offers, `WinUI/ComposerModelPicker.swift`; the
  mode and the permissions with each choice's explanation under it as the Mac shows them, `WinUI/ComposerChoicesFlyout.swift`; while a menu's choices are read, a
  spinner stands where it opens, then the menu, or Models unavailable with Retry, and nothing opens once it is closed,
  `WinUI/ComposerWaitFlyout.swift`), the context ring where the harness reports its window,
  and Send, whose tooltip names the key that sends; Stop replaces it while the turn runs
  and stops the turn through the harness's own cancel
  (`AppModel.interrupt`). When the card is too narrow for one row, the controls on the right move to a second row, in
  New task's composer as in a task's. The card casts the Mac's two shadows (`WinUI/CardShadow.swift`), deeper while its text has the focus,
  when it also has the Mac's accent border and halo; its text grows to 8 lines, 10 in New task's. While a turn runs, Enter sends as the follow-up setting says, steered into the turn or
  queued for after it, Ctrl+Enter sends the other way (Ctrl+Shift+Enter once Ctrl+Enter is the key that sends), and the queue-or-steer button beside Stop chooses either; the
  queued messages stand above the text with the Mac's actions for each (`ComposerQueueChip`). The keyboard's focus stays
  with a message's button while the queue changes and goes to the message box once that message has gone
  (`WinUI/ComposerQueueRows.swift`). Escape denies a
  waiting tool approval or stops the turn. "+" at the start of the bottom row adds files or photos and folders
  through Windows' own dialog, and a paste of copied files or of a picture with no text joins the draft rather than
  the text (`WinUI/ComposerAttachments.swift`, `Platform/Windows/WindowsClipboard.swift`): each is taken as the Mac's
  pickers and paste take it (`ComposerAttachmentIntake`, `ComposerDraftEditing.attachPastedImage`), a picture an app
  offered only as a bitmap is made a PNG first (`DeviceIndependentBitmap`), a shortcut stands for the file or folder it
  leads to on this PC (`WindowsShortcutFiles`), and each stands as a chip above the text,
  an image as its thumbnail. "+" › Connectors opens a list with a switch or a sign-in button for each connector, which stays
  open while several are switched and follows their states (`WinUI/ComposerConnectorsFlyout.swift`). Files, folders and pictures dropped anywhere on a message box are taken the same way; the
  box says so while they are held over it (`WinUI/ComposerDrop.swift`, `Platform/Windows/WindowsDroppedFiles.swift`).
  Dropped words come in plain where they are dropped, here and in the app's other boxes that take text
  (`WinUI/DroppedWords.swift`), because WinUI's own text boxes take no drop; the browser's address and a pairing link are
  replaced whole, and boxes for passwords, cards, wallet entries, times and ports take none. Beside the text of a message box they go to
  the caret. WinUI tells where a letter stands relative to the text inside the box, so the place of a drop is first
  moved by the box's border, padding and scrolling. A link and a picture dragged out of a web page look alike until they are
  dropped: both bring an address and a file that isn't on the disk. The message box attaches the file when it is a
  picture and takes the address otherwise; the other boxes take the address. A file that isn't on the disk and brings
  other words, such as a mail out of Outlook, is named as one that can't be attached. The message box counts a drop as an
  attachment under way while it is read, so a message sent meanwhile waits for it.
  Before a message, a queued message or a new task takes the draft, every file is looked at off the main thread
  (`AttachmentCheck`, shared with the Mac): a picture goes by its bytes, a HEIC, TIFF or BMP is made a JPEG or PNG
  (else sent by its path), and a file that is gone, empty or too large leaves the draft as it was and is named.
  "/" at the start of the text lists the harness's slash commands above it
  (`WinUI/ComposerCommandList.swift`), a host's window the ones the host runs from elsewhere; "+" starts one too. The
  list, its order and its keys are the Mac's (`ComposerCommands`, `ComposerTypedLists`): the arrows move, Enter and Tab
  take a command, Escape closes the list for that text. It stands in the card, not in a flyout, so the text keeps the
  focus. Codex's commands run as on the Mac (`CodexComposerCommands`), the side chat among them; Status opens the Mac's status panel over the composer (`WinUI/CodexStatusTray.swift`), and Code review,
  or a sent `/review`, asks what to review first (`WinUI/CodexReviewDialog.swift`): the uncommitted changes, or the
  work since a branch, with the repository's base branch chosen (`CodexReviewBranches`). "@" and a name list the
  files and folders of the task's folders the same way (`WinUI/ComposerMentionList.swift`), in New task's composer and
  a host's window too, where the host lists its own; the search, its order and what a choice adds to the draft are the
  Mac's (`ComposerFileMentionSearch`, `WorkspaceFileSearchIndex`, `RemoteComposerMentionIndex`). Both lists draw their
  rows with `WinUI/ComposerListRows.swift`. The composer
  holds the task's draft, the one the Mac's composer edits,
  and Send sends that draft (`AppModel.sendDraft`), taking the message as the Mac's composer takes it
  (`TaskComposerDraft.takeMessage`) and sending it as the person's message, which also declines a request the task
  waits on (`AppModel.sendPersonsMessage`, docs/REMOTE_PROTOCOL.md, `sendMessage`): a message the task does not take
  comes back to it and the card says why. Once the task is shown or the window comes to the front and its folder is
  gone, the Mac's notice stands over the card with what can be done about it (`WinUI/FolderMissingLine.swift`,
  docs/NATIVE_SESSION_STORAGE.md, "Continuing after a task folder is removed"). The composer redraws its controls
  only when what they show changes, not for every event a turn streams. A new token count changes only the usage ring
  (`ContextUsageRing.show`). As in the Mac's composer and the harnesses'
  own apps, Enter sends and Shift+Enter starts a new line, unless Send shortcut in Settings asks for Ctrl+Enter, always
  or for a text of more than one line (`WinUI/ComposerKeys.swift`). Each task starts with its own undo steps
  (`ComposerCard.forgetSteps`): Ctrl+Z never brings back what was typed for another task. The Mac's Markdown keys work in every message box
  (`WinUI/ComposerMarkdownKeys.swift` over the shared `ComposerMarkdown`): Ctrl+B, Ctrl+I and Ctrl+E mark bold, italic
  and code, a new line goes on with a list, Backspace after a marker removes it, and Tab and Shift+Tab indent a list and
  leave the box anywhere else; each is one step to undo, and none runs while a word is being composed or in shell mode.
  The Mac's live styling needs a rich text box and is not there. New task has the same field
  and Send, and a host's window the same card and chips (`WinUI/RemoteComposer.swift`). New task, under Home (`WinUI/NewTaskPane.swift`), is the Mac's home and starts a task
  as the Mac's does, from the Mac's home draft. Over it is one of the Mac's two views, **Now** until **Projects** is
  chosen (`NewTaskHomeView`, `WinUI/NewTaskHomeFrame.swift`). Now is the desk (`WinUI/NewTaskHomeDesk.swift`): what
  waits for the person, what runs, what finished, and today's events and scheduled runs. With the new design, which no
  released Windows app shows yet, one column takes the place of both (`WinUI/DesignHomePane.swift`). Projects are as the Mac's home
  lists them
  (`WinUI/NewTaskHomeListsView.swift`, from the engine's `NewTaskHomeListsProjection` and `NewTaskHomeListsLayout` over
  `AppModel.newTaskHomeActivity`), side by side in as many columns as fit: each project, then the chats, with the
  tasks that wait on the person, run or hold an unread result, then its latest tasks with their latest answer's first
  line; its open pull requests as the Claude app's pill, looked up with the person's own `gh` as on the Mac
  (`TaskPullRequestMonitor`); what its folder is on and what finished today; and the projects left alone for a while
  that still hold unfinished work. A project's name starts the new task there, Ctrl-click opens a pull request, and
  an unread result's or a left project's ✕ marks it read or sets it aside. A task that needs the person is answered
  in the composer's place, in its own conversation and composer under a line naming it
  (`WinUI/NewTaskHomeReply.swift`), until the person sends or answers there and the next task that needs them takes
  its place; Escape or Close preview gives the new task its composer back, and a double-click, like any other task's
  line, opens the task. Only the lines that changed are drawn again, and the page stays where it was scrolled to while
  the keyboard's focus is in a line (`WinUI/HomeRowFocus.swift`). As on the Mac, Tab goes from the message box to the
  lists and back, but somebody who came to the box with Tab goes on to its buttons (`WinUI/HomeTabTurn.swift`). While no project has anything to show, the recent tasks are there instead; Import conversation…
  and Import Conversations from Other Apps… stand over either, since Windows has no File menu. Scheduled tasks are listed
  as on the Mac, and one opens in Scheduled tasks. Over the title stand what runs low, the usage summary and the chosen folder's rows
  (`WinUI/HomeNotices.swift`), one of which turns on New worktree while another task runs in that folder. At its foot are
  the Mac's large title (`NewTaskHeroTitleKind`), whose project name opens the project menu, the chip that chooses
  where a task without a project starts, and the composer card, whose bottom row holds the harness with its mark (a
  harness whose CLI Yardlet found; its menu ends with Manage harnesses), the account, the primary folder of a project
  with several, whether a project in a Git repository is worked on locally or in a new
  worktree, the permission and the model, and Start task. Where the task works
  is a project, a folder chosen in Windows' own folder dialog (`Platform/Windows/WindowsFolderPicker.swift`) or a
  chat with no project, and the model, effort and permission are what the harness takes before its task exists, from
  the menus the Mac's controls read and with the Mac's question before a choice that skips asking. The account chip
  opens the Mac's account list (`WinUI/NewTaskAccountPicker.swift`, over the rows of `WinUI/AccountRows.swift`):
  Automatic where it is offered, each account with what is left of its limits, when they reset and when that was read,
  Refresh usage, Sign in on a signed-out account, Add another account and Manage accounts. The flyout is narrower than
  the Mac's popover, so the bars stand under an account's name. A harness whose
  login reads signed out says so in the card with Sign in, and its account chip says it too. Choosing a task
  reads its saved history as the Mac does (`refreshConversationStatus`, which starts no turn), and its conversation
  draws from the projection the Mac's timeline reads; a change to files opens to each file's diff.
- **Archived tasks.** Archived tasks, in the account menu at the foot of the sidebar, lists this computer's archived tasks
  (`WinUI/ArchivedTasksPane.swift`, `AppModel.loadArchivedTasks()`) with their project and harness, and
  a search over their titles, earlier titles, projects and harnesses, as the Mac's list. Choosing one reads its
  conversation from the harness's own history without starting it (`ArchivedTaskReading`,
  `AppModel.readArchivedConversation`) and draws it read-only in the main window's conversation view, with Load more
  history where the history has more, and the Mac's note that the task is archived with Unarchive under it.
  Unarchive (`AppModel.unarchive`) puts the task back in the sidebar and shows it. A host's window lists the host's own archived
  tasks (`WinUI/RemoteHostArchivePane.swift`, docs/REMOTE_PROTOCOL.md, `archivedTasks`) from the menu at the foot of its
  sidebar, the paired computer's menu in the main sidebar and the command palette, with the same search, Unarchive on
  each row and Load more, and, as the Mac's, without reading their conversations.
- **Scheduled tasks.** Scheduled tasks, under Home at the top of the sidebar as on the Mac, opens the Mac's schedules
  screen in the main window (`WinUI/SchedulesPane.swift`, over the engine's `ScheduledTaskCenter`): New scheduled
  task and Import Schedules from Other Apps… (`WinUI/ScheduleImportPane.swift`, over the Mac's
  `OtherAppScheduleCatalog`), then the schedules by the day they run next (`ScheduleListSections`, `ScheduleText`), the Claude sessions' own
  schedules with their harness's mark and next run, and Off and Completed folded (`WinUI/ScheduleFoldHeader.swift`):
  Off with a warning while a schedule in it stopped itself, Completed with Delete All… in its "…" button, and either
  unfolds when a schedule in it is opened from elsewhere. Each row has the harness's mark, the next
  run, its state and a menu with Run now, Pause or Resume, Edit… and Delete…. The chosen one's page has the same
  buttons, the notice of a schedule that turned itself off or came from another app, its details, instructions and
  runs by day, a run opening the task it started (`ScheduledTaskDetailProjection`, `ScheduledRunRow`, which the Mac's
  page reads too). A host's window has the same screen over the host's schedules (`WinUI/ScheduleSource.swift`), in the
  host's time zone; Home's lines and the calendar's runs open it there too. New scheduled task and Edit… open the Mac's editor as a dialog over `ScheduleDraft`
  (`WinUI/ScheduleEditorDialog.swift`): name, instructions, daily, weekly, every few hours or once, and each run as
  a new task in a project or chat with its harness, or continuing a task. The WinUI projection has no time or date
  picker, so a time is an hour from a menu, in the region's 12 or 24 hours, and a minute typed as 00 to 59, a date a
  year, month and day from menus that leave out the past (`WinUI/ScheduleMomentFields.swift`, over the window-free
  `WinUI/ScheduleMomentParts.swift`). Weekdays and Every day stand after the day boxes, the task to continue is chosen
  from all tasks with a search field (`WinUI/ScheduleTaskPicker.swift`), and Ctrl+Enter saves. A new task has its account, model, permissions and browser profile there too
  (`WinUI/ScheduleRunChoices.swift`). Over a host's schedules the same editor asks the host what it offers each time a
  choice changes (`RemoteScheduleOptions`, `WinUI/RemoteScheduleDesk.swift`), saves there, and stays open with the
  reason when the host refuses. After a save whose answer was lost with the line it looks once in the host's list when
  the line is back, and closes only when what was sent is found there.
- **Import conversation.** Import conversation…, New task's link as on the Mac's home, opens a dialog over the window
  with the Mac's sheet's look (`WinUI/ImportConversationPane.swift`) and continues a conversation a harness's own CLI
  or app started, as the Mac's File › Import conversation… does (docs/NATIVE_SESSION_STORAGE.md, "Importing
  conversations from other apps"): Claude Code, Codex, Antigravity CLI and each other ACP agent installed whose
  history Yardlet reads, side by side; a project's folder, or one chosen in Windows' folder dialog with the project
  menu's Choose folder…; and the account the harness's new tasks start on, with a menu when there are others.
  The list is the engine's (`AppModel.importableConversations`), each conversation with its title and when it was last
  active, and Load more history when the harness has more. Choosing one imports it, or finds the task that already
  continues it, closes the dialog, and the main window shows that task with its row chosen; the task reads the
  harness's own history as
  it opens and attaches on the first send. A folder goes to a harness as Windows writes it (`PathRules.nativePath`,
  `C:\Users\me\proj`), not as a file URL's path (`/C:/Users/me/proj/`): ACP's `cwd`, which an agent compares
  character for character with the folder it saved a session in, and the name Claude Code gives the folder's history
  under `projects` (`C--Users-me-proj`), and every folder a Codex request names (`CodexProtocol.folderPath`: a thread's
  `cwd` as it starts, resumes and lists, its configuration, skills and plugins, and its other roots), which Codex
  resolves as a terminal's `codex` would. Without `CLAUDE_CONFIG_DIR`, Claude Code's
  config folder is `.claude` in the profile folder (`USERPROFILE`), as Node.js's `os.homedir()` finds it on Windows
  whatever `HOME` says. For Codex, the search also asks its own history search (`CodexHistorySearchProjection`), as the
  Mac's does.
  Import Conversations from Other Apps… beside it is the Mac's bulk import (`WinUI/OtherAppImportPane.swift`): what the
  Claude and Codex apps, their CLIs and Antigravity CLI have, by project, with boxes to choose from.
- **Conversations.** `WinUI/ConversationTimeline.swift` draws the engine's `ConversationPresentation` for a task's
  own conversation and a host's, in the Mac's column: at most 768 wide and centered, a 32 gutter, text at 14 with the
  Mac's spacing between lines, blocks and turns. The request dock, the composer, its edit banner and the notices above
  it keep the same edges (`WindowsTheme.conversationColumn`), as the Mac's `conversationColumn()` does. Each turn is laid out as the Mac's (`WinUI/ConversationTurnElement.swift`):
  what was sent as the Mac's gray bubble on the right with no name over it, clipped past 20 lines; the header that
  folds a finished turn's work under how long it worked; runs of calls folded on their summary lines, which open into a
  ringed box with a line for each call (`WinUI/ConversationWorkLines.swift`); while the turn runs, one live line with
  what the provider does now, its steps and time; the answers; and how the turn ended, with Retry and sign-in where the
  Mac's error card offers them. The grouping, the summaries, the live line, the fold and where each line starts are the
  engine's (`ConversationWorkGrouping`, `ConversationWorkSummary`, `ConversationLiveWork`, `ConversationWorkDisclosure`,
  `ConversationTurn.drawsHeader`), and what the person opened stays open as a turn redraws. A command shows the last 12
  lines of its output, with the rest behind Show more once it ended (`WinUI/CommandOutputBox.swift`). A line that opens is a
  toggle, which tells assistive apps whether it is open. A conversation opens at its latest turn and follows its end
  while the view is there. A turn that did not change keeps what it drew, and one that redraws leaves its question and
  request cards where they are, so an answer being typed keeps the keyboard's focus while the turn streams. When
  Codex asks another question meanwhile, or one of several is skipped, the card goes on with the answers of the questions
  that stay (`OpenAnswers.Draft.carried`). An open run of
  calls and the open live line keep their lines too (`WinUI/ConversationWorkFold.swift`): only a line that changed is drawn
  again, and new output of a running command goes into the box that is open. The live line becomes a summary line between
  two commands and comes back with the next one. Both stand in the same fold, so an open run keeps its lines, their
  selection and the keyboard however many commands follow. The keyboard goes to the line that folds the work when the
  turn ends, also from a row of a long turn that goes then (`ConversationTurnElement.WorkKeyboard`). An opened run shows
  its first 30 calls, with 30 more behind Show more; the running one shows all, and a call a link leads to is reached by itself. The opened work of a
  long turn is drawn in rows of about 30 lines (`ConversationTurnRows.splitOpened`), those in view first and the others as
  they are scrolled to. An opened edit makes the lines near its view, 20 at a time (`PreviewLineBlocks`), and a change of many
  files shows the first ones, with the others behind Show more. As on the Mac,
  only the latest turns are drawn (`ConversationTurnWindow`, 10 at first), so what an update compares and draws in the window is bounded by those
  turns however long the history. A conversation that opens at its end draws its last turns first, until they fill the view and
  half as much again, and the older of the ten one by one a moment later (`ConversationOpening`). Those wait above the page's
  top, under a negative margin, where they move nothing, and are joined to the page in one layout once it stands still.
  What needs them sooner (opening Find, Home, Page Up, a scroll near the top) draws the rest at once. Nothing is
  drawn ahead while the page is unseen. A jump to a turn that is not drawn (a Find match, a history result, a link to a call,
  a turn's mark, the place a task was left at) draws that turn first and what fills the view below it, not every turn down to
  the end; above a Find match, also what fills half the view, so that it stands in the middle as on the Mac. The drawn
  turns then have a lower edge (`ConversationOpening.last`), two views of turns are kept ready below the
  reader as they scroll, and up to five turns above join as at an opening. A page with a lower edge never counts as being at
  its end, so an answer that is being written moves nothing; Latest response and End draw the last turns at once, and Find
  searches all loaded turns whether they are drawn or not. A jump to one of the three turns beside the drawn ones keeps those. While the pointer
  rests on a task's row, its saved conversation is fetched and the Markdown of its last ten turns' answers is read off the
  window's thread (`TaskConversations.readAnswersAhead`), except with battery saver on. Scrolling to the top draws 10 more (`TranscriptTopLoading`), and Load more history
  above them does the same. Past the turns already read, both read earlier ones from the harness
  (`AppModel.readEarlierConversation`), and what is being read stays in place as they arrive. A Codex turn with more
  items has Load more items. Answers draw their
  Markdown from the engine's reading of it (`WinUI/MarkdownView.swift`, `TranscriptMarkdownDocument`): bold,
  italic, code, struck and linked words (a web link opens in the task's browser panel, where there is one, and its menu
  offers the default browser too, `WinUI/ConversationLinks.swift`; a file opens in the Files panel, a task's link its
  task, a mail link the mail app, and any other address, such as a script, stays plain words,
  `ConversationLinkPolicy`), lists, quotes, code blocks with their language, Copy and the Mac's colors
  (`TranscriptCodeSyntax`; View full code shows a long one whole in a dialog, and Find opens it in its place),
  tables as cards, whose columns share the conversation's width as the Mac's do
  (`TranscriptTableWidths`) and scroll sideways when there are too many, and rules; code is in Cascadia Mono, or Consolas where it is missing.
  The app brings the font's file (`Resources/Fonts`), because the installed one comes with Windows Terminal: an update of
  Terminal moves it away, and XAML ends the app when a font it draws with is gone. A message's
  copy shows while the pointer is over it or the keyboard's focus is in it. A file's change opens to the Mac's diff box
  (`WinUI/FileChangeView.swift`). Pictures are drawn as the Mac draws them (`WinUI/ConversationImages.swift`): a sent
  message's images as squares above its bubble, and a call's pictures (`ConversationTool.pictures`: its own, then its
  MCP result's) small at the end of its folded line and whole when it opens; one that cannot be read shows its name.
  A click on a sent image or an opened call's picture shows it fitted to the window under its name, closed with Close
  or Esc. An answer's own pictures stand in the Mac's rows (`WinUI/AnswerPictures.swift`, `TranscriptPicturePlacement`),
  each at the size its file's head gives (`ImagePixelSize`) before it is read; a file that is no picture, a page's
  picture and one that cannot be read are a small line that opens what it names, and another computer's answer never
  shows a file of this one. A finished Mermaid block is drawn as its diagram (`WinUI/DiagramBlock.swift`,
  [CONVERSATION_MEDIA](CONVERSATION_MEDIA.md)) and stays code until it is, and where the drawing fails. A compaction is
  the Mac's marker between two rules, and a plan limit's card (`WinUI/ConversationNotices.swift`) lists the limit's windows and offers what the
  Mac's does from the same actions (`AppModel.providerNotices`): a banked reset (`WinUI/UsageResetButton.swift`, which
  Settings › Harness Accounts shows too), continuing under another account, continuing on its own when the limit
  resets, or Resume. A turn's sent message
  offers Edit message where the turn can be edited (`ConversationTurnActions`), which starts the engine's edit in the
  composer (`AppModel.beginCodexEdit`, `AppModel.beginClaudeEdit`) with the Mac's banner and Cancel edit above it,
  and a failed turn's error card offers Edit request, which puts its request back in the composer. The last answer
  offers Fork from here where the harness can branch (`ConversationTurn.place(of:)` says which message carries what on
  both apps), and Copy full response when a turn has more than one answer. Claude Code's latest message offers Restore
  files…, whose dialog (`WinUI/FileRestoreDialog.swift`) is the Mac's sheet: a checkpoint, a preview of the files, and
  only then the restore. Its buttons are held by `PressUnderWay` while it works: one that is switched off passes the keyboard
  to Close, and a second Enter closed the dialog. What came is said to a screen reader. Sizes are the
  Mac's, except that none goes under 12, Windows' Caption size.
- **Requests.** A task's oldest pending request stays above the composer. Up to two edges behind it show that
  more requests are waiting. The dock takes at most 60% of the conversation height and a tall card opens scrolled
  to its answers. The card has a neutral background and border. When a command has a description, the tool name
  appears above it. Deny comes first, wider allows share a split button when the engine groups them, and the
  primary answer comes last. The local task's oldest approval shows its composer's Enter and Escape keys.
  Questions use the engine's stepper, with a preview where available beside the answers, or under the chosen one in a
  narrow card (`WinUI/QuestionPreview.swift`), a custom answer, Skip and Next. The fields for an answer and for what to
  change in a plan take several lines, grow to four and then scroll; Shift+Enter makes a line in an answer. Only a
  hovered or selected option has a fill. Plans take a change request and MCP forms show their fields and validation.
  An answer follows the route the engine makes from the form input. Its result stays in the turn as a muted line,
  with the answers to a question or form underneath. A streaming update preserves the draft in the current card.
- **Session rail.** A local task's rail stands beside its conversation with the Mac's cards: environment, settings,
  context, usage, connectors, progress, outputs, changes, suggested tasks, agents and background tasks
  (`SessionRailContent`). `WinUI/RailFeed.swift` reads them at most twice a second, and only while the rail is on
  screen; `RailPane` redraws a card when what it shows changed. The rail is 280 px wide and keeps the Mac's rules for
  when it fits (`SessionRailPlacement`); where it doesn't, it opens over the conversation, and Escape or a click
  outside closes it. The header's button, Ctrl+Alt+I and the command palette show and hide it. A card's menu moves,
  hides and shows cards, and Alt+click folds or opens them all. The Changes card has the pull request's details from
  `PullRequestDetailCenter`, as on the Mac (`WinUI/RailPullRequest.swift`). A click on an output opens it in Files, as a
  file link of the conversation does, also in a paired computer's task; Open in its app in its menu starts the program.
  An agent opens its conversation beside the task and
  a background command its output (see below). While the rail is off screen, or a card of running work is hidden,
  a bar above the message box says how many run and unfolds into their list (`WinUI/BackgroundTasksTray.swift`).
  A card is dragged by its header onto the card it should stand above. While an agent uses a tab of the
  task's browser and the panel doesn't show it, the preview card has the page's picture with a click that opens the tab
  (`WinUI/RailBrowserPicture.swift`). The Mac draws the tab's own surface there; here Yardlet asks the page for a small
  picture every two seconds, or six while the agent rests, and none while the window is minimized or hidden or nobody can
  look at the PC. A window that is only covered by others goes on asking.
- **Subagents.** A subagent in a conversation has the Mac's card (`WinUI/ConversationAgentCard.swift`): its state,
  input and output, and buttons that open its conversation, move it to the background and stop it. Conversations and
  outputs open in the side panel in place of Review or Files, which come back when they close
  (`WinUI/TaskDetailPanes.swift`, `ChildConversationPane`, `TaskOutputPane`). What is being stopped is kept per task
  (`TaskAgentControls`), so the rail and the conversation show the same. After a restart the card still opens the kept
  conversation of a subagent that Yardlet ran. In a paired computer's task, the card opens
  and stops a subagent if that computer offers it.
- **Codex's written questions.** Questions that Codex writes into its answer (`:::question_for_user`, as when it plans)
  can be answered by pressing, as on the Mac, while that answer is the last one of the latest turn and the turn has ended
  (`WinUI/WrittenQuestions.swift`, the card of `WinUI/RequestCard.swift`). The recommended or only option starts chosen,
  and all answers go as one message. An answer begun there waits while the person looks at another task, and stays to be
  read while another turn runs. Anywhere else, and in a paired computer's task, the questions are text.
- **Codex's sandbox.** Codex holds commands back on macOS with what the system has; on Windows it needs a sandbox that is
  set up once for each Codex home. Its own terminal asks for that at its first start, an App Server client has to. Without
  it Codex asks before every command it doesn't know to be harmless and before every edit, whatever the permission says,
  and a command that is allowed runs without limits. A Codex task whose permission counts on the sandbox (Ask for
  approval, Approve for me, Read only) asks that home's Codex once with `windowsSandbox/readiness`, over an App Server of
  its own that ends with the answer (`Adapters/Codex/CodexSandboxClient.swift`), unless the home's `config.toml` has
  `sandbox = "unelevated"` under `[windows]`, which needs nothing more. A Codex that doesn't know the method, or says it is
  ready (also with a sandbox of another kind), gets no notice. Otherwise a
  notice stands above the message box (`WinUI/CodexSandboxTray.swift`) and in Settings › Harnesses › Codex, with the
  two ways Codex has: **Set Up** (`elevated`: Windows asks for an administrator's permission once, and commands run as
  users Codex makes) and **Set Up Without Administrator** (`unelevated`). `windowsSandbox/setupStart` starts it,
  and `windowsSandbox/setupCompleted` on the same connection ends it, for which ten minutes are left. Codex tells nothing
  of it to threads that are loaded, so its running programs start anew: idle ones at once, others two seconds after their
  turn, as after an update of a CLI (`AppModel.endReplacedRuntimeSoon`). **Not Now** puts the notice away in the tasks of
  that account; Settings keeps it for the default one. Yardlet writes nothing into `config.toml` itself.
- **Waiting agents.** An agent or a subtask that waits for approval or asks a question has its request card under its row
  in the rail (`WinUI/RailRequestCards.swift`), the same card as in a conversation. A card is kept while its request
  waits, so an answer being typed stays when the rail redraws.
- **Window tabs.** Tasks open side by side as tabs in the main window's title bar (`WinUI/WindowTabRow.swift`), from the
  store the Mac uses (`SplitStore`, `WindowTabProjection`), with its widths (`WindowTabWidths`). The row shows with
  two tabs, or with one while New task or a page such as Settings is shown. Ctrl+T, or +, opens New task for another tab, and Ctrl+click, a middle click or Open in New Tab
  on a sidebar row opens that task in one. Ctrl+W or a middle click closes a tab, Ctrl+Shift+T or the command palette
  brings the last closed one back, Ctrl+Tab and Ctrl+Page Up or Down go through them, and dragging reorders them. A tab's menu pins it and
  closes the others. A paired computer's task can be a tab too. The computer's
  own window has the same row, and Back and Forward (`WinUI/RemoteHostTabBar.swift`), over the rules it shares with the
  Mac's (`HostWindowTabs`). It pins no tabs and forgets them when it closes.
- **Split view.** Tasks stand side by side in the main window as in the Mac's split view (`WinUI/SplitTaskPanes.swift`),
  with `SplitStore`'s panes, sizes and focus. Each pane has its own header and its own `TaskSurfacePane`, the
  conversation, message box, session rail and side panel of one task. Open in Split View on a sidebar row,
  Ctrl+Shift+D (right) and Ctrl+Alt+Shift+D (down) split the focused pane, Ctrl+Alt+arrow keys or a click move the
  focus, Ctrl+Alt+Enter maximizes a pane, Ctrl+Alt+W closes one, and dragging the line between panes resizes them
  (`SplitPaneSizes`). The split view's name in the title bar renames, pins or ends it, or archives its tasks. A pane can
  also hold a paired computer's task or one personal agent (`WinUI/PaneGuests.swift`): from the same menu of their rows,
  or by choosing one while the focused pane is empty. A task its conversation leads to opens in place of the split view,
  as on the Mac. The sidebar lists a split view as one row in place of its tasks' rows,
  with their state and the Mac's menu (`SidebarProjection`). A task's row can be dragged onto a split view's row, between the
  window's tabs or onto a half of the task or pane on screen, which opens it there (`WinUI/TaskDrag.swift`). A tab
  pulled down out of the row goes there too, and so does a pane by its header, which changes places with the pane it is
  dropped in the middle of. Without a row of tabs the shown task's title bar takes a task instead, which opens in a tab.
  Esc, or letting go where nothing takes it, leaves everything where it was, also a tab that has moved along its row.
  The keyboard's focus stays with a tab of the side panel while others open or close. A press on a tab, or a choice from
  its "+" or its New tab page, gives the keyboard to what it shows, except to a web page that was already open. These tabs
  are dragged into another order the same way, and a task's
  tab can leave the panel for the tab row or a pane.
- **More than one window.** New Window (Ctrl+Shift+N, the command palette, the account menu) opens another main window,
  from a paired computer's own window too, over the same model (`WinUI/MainWindows.swift`). Unlike on the Mac, whose
  windows show the same tabs, each has a `SplitStore` of its own, so two windows show different tasks. `SplitWindows` holds these stores and knows the front one,
  the window used last, which `AppModel.splits` and `SessionStore.selectedSessionID` stand for. The first window's tabs are
  kept in `splits.json`, the next ones' in `splits-2.json` and so on, each window's place beside them in the preferences,
  and all windows open again at the next start: the first window opens and is filled alone, then the others come behind it
  one after another, without the keyboard, unless a notification asks for one of them sooner. A window saved maximized
  opens before the first as Windows can't maximize one behind another, and is filled after it (`WinUI/StartingWindows.swift`).
  Closing one of several windows ends that window alone and forgets its
  tabs; the last one hides to the notification area as before. A task open in two windows has one draft, one side panel
  and one conversation in both. A browser tab's page stands in one window at a time, the front one; the other shows
  Show Here in its place. A fork, an original or imported conversation and a subagent's task open in the window where they
  were asked for (`SplitWindows.askedPlace`), and only while it still shows what it showed then. Each window can have a
  picture open (`WinUI/WindowDialogs.swift`), and closing a window closes its dialogs. A question such as what to review
  is asked in one window. The feedback form is open once in the app: asked for again, it comes forward with what was
  written in it. A note whose window is closed before it was sent is in the form the next time it is opened, under the
  same ID, so that one that had just gone out isn't delivered twice.
  A task's row of the sidebar can be dragged into another main window, onto its tabs, a half of a pane or its sidebar, and
  does there what a drag from that window's own sidebar does (`TaskDrag.mainWindows`). The window under the pointer is
  found through screen pixels (`WindowsDropWindows`), so the screens may have other scales; where another program, a
  dialog or a menu stands in front, nothing takes the drop. As on the Mac the other window doesn't come forward. A paired
  computer's own window takes no tasks from other windows and gives none, and tabs, panes, panel tabs and rail cards stay
  in their window.
- A press or Enter on the sidebar row of the task or agent already shown gives its message box the keyboard, as on the
  Mac. The arrow keys show each task they step to and leave the keyboard on the row.
- WinUI brings a window forward when anything in it gets the keyboard's focus. So a window that shows another task while
  the person is in another Yardlet window leaves the keyboard alone, and its message box gets it once that window comes
  forward other than by a click (`WinUI/WindowKeyboard.swift`). The same holds for work that ends in a window behind and
  draws its buttons anew: what gives the keyboard back asks `WindowKeyboard.waits` or `WindowKeyboard.give` first.
- **Who gets the keyboard late.** What a press asked for may be ready seconds later: a side chat, a fork, a file, a web
  page, a paired computer's task. It takes the keyboard only if the person has pressed no other key or button in Yardlet
  since (`KeyboardPromise`); a modifier alone, a held key's repeats and the second press of a double click don't count.
  Otherwise it is shown and the keyboard stays. The message loop hands every key and pointer press to `WindowKeyboard`.
  A new task is the exception: somebody who sends it and types on in New Task goes on in its message box.
- **A dialog with a field gives the keyboard back.** A `ContentDialog` remembers what has the focus when it opens and
  returns it on closing. A field that takes the focus in its own `loaded` handler comes before that, so the dialog
  remembers its own field, which is gone at the end, and the keyboard lands on the window's first control. Such a field
  takes it with `dialog.begins(at:)`, or with `takesKeyboardWhenShown()` where the dialog isn't at hand
  (`WinUI/WindowKeyboard.swift`).
  When the shown task goes by itself, such as one archived on the phone, the conversation shown next gets the keyboard and
  not its message box, so the rest of a sentence isn't written into another task. A request answered elsewhere leaves the
  keyboard to the conversation too. A page an agent hands over only adds its tab while the person types in a window so
  narrow that the panel would cover the message box.
- **Who gets the keyboard when a pressed button goes.** WinUI passes it to the next tab stop at once, where a second Enter
  does something else: after Cancel on an account change it sent the draft or allowed a request. So a part that goes,
  is switched off or is drawn anew says where its keyboard belongs: `KeptKeyboard` finds the same control again,
  `KeptKeyboard.handOn` names the next one, and `KeyboardRest` holds it where every button left would do something, as
  after an answer to an invitation.
- **What was asked of a task and isn't done yet.** `Presentation/TaskPresses.swift` keeps it, for this computer's tasks
  in `AppModel.presses` and for a paired computer's in `RemoteHostModel.presses`. Archiving, deleting, forking, moving,
  resuming and the like show the ring in the task's row that renaming has, once they take longer than 0.3 seconds, and
  Archive and Delete are off meanwhile. Stop is dimmed from the press until the turn ends, for 10 seconds at most, so
  that it can always be pressed again. A Stop on a paired computer that isn't answered within 5 seconds also asks whether
  the line is still there. A fork of a paired computer's task, a new task there, or one that a command starts there,
  opens where it was asked for, unless something else is shown there by then. A new task that starts while Mail or another
  page of that computer covers New task opens when the page is closed. One that starts late doesn't open over the next
  message being written there.
- **Back and forward.** The buttons at the start of the title bar (`WinUI/HistoryButtons.swift`), Alt+Left and
  Alt+Right, and a mouse's back and forward buttons go through the tasks shown in the current tab, from
  `SplitStore`'s history. On a page such as Settings, back returns to the task. While the command palette is open, a
  mouse's buttons do nothing. The palette keeps the keyboard until it is closed; a task opened from a notification or the
  notification area closes it.
- **Task Resource Usage.** The account menu and the command palette open a window (`WinUI/TaskResourceWindow.swift`) with
  the Mac's rows (`TaskResourceMonitor`, which reads every 3 seconds, every 10 on Windows while nothing runs and no shell is
  open, and every minute while besides no window can be seen). A column's head sorts by it, a second press turns the order around, and a new
  column of numbers starts with the largest, as in Windows' Task Manager. While the pointer is over the list or the
  keyboard is in it, the numbers go on changing but the rows keep their order, and a new task comes last.
- **Zoom and interface size.** Ctrl+plus, Ctrl+minus and Ctrl+0 zoom every window through the Mac's levels
  (`InterfaceZoom`), also while the command palette is open, and Settings › Appearance has the Mac's interface size.
  Both scale the window's whole content (`WinUI/InterfaceScale.swift`). A flyout with content of its own, such as the composer's choices, grows and shrinks
  with it as far as WinUI's widest flyout allows (`InterfaceFonts.fill`); menus, tooltips and dialogs keep their size.
- **Terminal.** Ctrl+J, Ctrl+` or the title bar's button opens a task's terminal below its conversation and side panel
  (`WinUI/TaskTerminalPanel.swift`), with the Mac's tabs, split, saved tabs, notice about another folder and questions
  before a running program is closed (`TaskWorkspaceState`). The shell is PowerShell 7 when it is installed and Windows
  PowerShell otherwise (`Platform/Windows/WindowsShell.swift`), in a ConPTY
  (`Platform/Windows/WindowsPseudoConsole.swift`), and SwiftTerm's parser keeps the screen (`WindowsTerminalScreen`).
  SwiftTerm has no view for Windows, so `WinUI/TerminalGridView.swift` draws each row's text at the columns the parser
  gives it, in the Mac's colors (`TerminalPalette`), and a text box with no look of its own takes the typing, so an
  input method composes there. While the terminal has the keyboard, Ctrl with a letter and the function keys go to the
  shell instead of the window, except Ctrl+J or the key chosen in its place; any other key that is no shortcut of the
  window goes to the shell as xterm sends it. Ctrl+Shift+C and Ctrl+Shift+V copy and paste, Ctrl+C copies while
  something is selected. A program that asked for bracketed paste gets every paste in its marks; for any other, several
  lines are asked about first, because each would run at once, and control characters are left out of every paste
  (`Platform/Windows/TerminalPaste.swift`). Files copied in File Explorer are pasted into a terminal of this PC as their
  paths, quoted for the shell that runs in it (`Platform/Windows/TerminalShell.swift`). A program that asked for the mouse gets every button and the wheel, unless
  Shift is held or the view is scrolled back. ConPTY places text by row and column, so Clear sends Ctrl+L to PowerShell
  at its prompt and otherwise empties only the rows above the cursor, which stays where the program has it.
  Shift+Page Up and Page Down scroll, Ctrl+click opens a link, and Attach Selection to Message (Ctrl+Shift+L) puts the selection in the message box. Agents read the task's tabs with `read_terminal` while Settings › General ›
  "Share the terminal with agents" is on. A code block offers Run in terminal as on the Mac
  (`TerminalCodeBlockCommand`), one marked as PowerShell too, and so does a command an agent ran. What is written for
  PowerShell goes in as it is; anything else goes through Git Bash unless PowerShell certainly reads it the same way,
  and has no button where Git Bash is needed but not installed (`Platform/Windows/AgentCommandInTerminal.swift`).
  A block of one line marked as `cmd` or `bat` goes through `cmd /c` unless PowerShell reads it the same way; more lines
  have no button, as one `cmd` would not keep what the line before changed. A copied `PS C:\…>` prompt is left out.
  Windows PowerShell 5.1 can't read `&&` and `||`: after its own error the message box's shell says what to write instead.
  Under a company's language limits (Constrained Language Mode) the message box's shell reads the
  command with cmdlets alone.
  While Claude Code runs a command, its line also has the Mac's buttons to stop it or to move it to the background. A
  paired device with the Terminal permission opens and types into
  this PC's terminals as it does a Mac's (`Platform/Terminal/RemoteTerminalBridge.swift`, REMOTE_PROTOCOL.md §15.29): the
  shell is an ordinary tab of the task, has the size of the view used last, and waits for a device that reads slowly. A
  shell taller than the panel shows the rows around its cursor. While a panel beside more than 1,000 rows of scrollback is
  dragged, the shell gets its new width once the drag rests for 80 ms (`Platform/Windows/TerminalSizePace.swift`). A task in a host's window has the same panel on the
  host's terminals when the host allows them: `NativeTerminalSession` then runs over `RemoteTerminalHosting`
  (`Platform/Terminal/`, shared with the Mac) instead of a console here, and closing the window leaves the host's shells
  running. The host's own console answers what programs ask of the terminal, and its links open as those of the host's
  conversation do.
- **A paired computer's task.** While its line is down, Retry, "Implement this plan?" and Send on a question's card stay
  where they are; half a second after it dropped they are off until the host's list has come again, and an answer can
  still be written. Its window has the Mac's side panel (`WinUI/TaskSidePanel.swift`): Review, Files,
  terminals and the host's browser tabs, and the session rail (`WinUI/RemoteHostRail.swift`) with the host's cards. A
  file a conversation or a terminal names opens in Files, at its line, by the path the host wrote and never on this
  computer. A page on the host's localhost opens in the browser tab, any other in the default browser. The browser
  (`WinUI/RemoteBrowserPane.swift`, `WinUI/RemoteBrowserPage.swift`) draws the pictures the host sends and gives it clicks,
  drags, the wheel and typing; a hidden text box takes the keys, so an input method composes here and the host gets the
  finished text. Keys go under the names hosts take (`WinUI/RemotePageKeys.swift`), so Ctrl works as Command does on a Mac.
  When there is no page to draw it says why (`RemoteBrowserModel.cover`, the same on the Mac): the host is away, its tabs
  couldn't be read, the task has none, or no picture has come for 8 seconds; the second and the last offer to try again.
  A Mac whose Yardlet doesn't hold its frames during a screenshot sends the page drawn small in the corner each time its
  agent takes one (docs/BROWSER_HOST.md, "Frames while a screenshot is taken"). Up to 0.11.37 a Mac also does so by itself
  where it has no frame to copy: after a page is opened, loaded or resized. A picture that shows the page before it at a
  smaller scale in its upper left corner is therefore left out (`WinUI/RemoteShrunkPage.swift`, compared as grey pictures of
  128 pixels): on a tab the agent uses, and with a Mac of 0.11.37 or older on every tab. After 0.6 seconds the host is asked
  for a page one row lower or higher, which makes it draw anew, at most every 10 seconds; one that is still small after 2.4 seconds is drawn. A whole
  picture right after a small one that shows the same page again waits for the sharper one the host sends next.
  A host sends a coarser picture while its page moves and a sharp one once it rests; a Mac up to 0.11.37 does so as soon as two
  pictures come within 180 ms, so the text of a page that only paints would go soft and sharp again and again. A picture whose
  JPEG tables are coarser than those of the page shown is therefore compared with it at an eighth of its size
  (`WinUI/RemoteSharpPage.swift`): when nothing changed it isn't drawn, and when less than 60 % did only the changed places,
  joined into at most three, are drawn over the sharp page (`WinUI/RemotePagePictures.swift`); until the next sharp picture
  these places only grow, so no edge between sharp and soft jumps to and fro. When a tenth or more changed, a coarser picture of
  such a Mac waits up to 0.7 seconds for the sharp one, so a page that took a step goes from sharp to sharp. A page that has
  moved for 1.5 seconds without half a second's rest is drawn as it comes, only the first coarser picture after a sharp one
  still waits for the next; one the person has just used is drawn at once. A newer host sends a coarser picture only after two
  seconds of movement, so there is nothing to wait for. An empty picture between two pages waits up to 0.6 seconds as a
  small one does. A picture may also leave out the page's scroll bars. The page
  then stands where the size the host was asked for puts it, and the last picture with the bar stays below.
  A tab that was shown before shows its last picture, which takes no clicks, for up to three seconds until the host sends a new
  one; when the watched tab is closed there, its own last picture stays for up to a second. A bar that waits for an answer here
  (a handoff, a permission) doesn't change the size the host draws the page at: the picture is drawn a little smaller while the bar is there, so all of the page can be reached and it isn't laid out
  anew each time one comes or goes. Only where less than 70 % of the height is left does the host get the smaller size. A
  press or a key that the host refuses because the page went on brings no bar. One refused because a window or a dialog waits
  there does, until a press is taken again; that bar, as any refusal's, lies over the upper edge of the page, which stays
  where it is, on the Mac too. So does the line that names a window or a dialog somebody has to answer there; it comes only
  after a second, as an agent answers most of them by itself, not beside a refusal, and can be closed. A tab keeps its width for
  the first 1.5 seconds its page loads and shows the ring only after half a second. Letters, keys and clicks that a short
  loss of the line may have swallowed aren't sent again, as the page may have gone on; a bar like a refusal's says so and stays
  until the next click arrives, on the Mac too. A drag has at most three places on their way and then sends only the newest, and a held key is left out while
  four are unanswered, so neither goes on after the hand stops.
  While a turn runs there and the panel shows no page, the rail names the page the host's agent last acted on, the same on
  the Mac, and opens it (`RemoteHostModel.railBrowser`); it has no picture, as a connection watches one page at a time.
  In the other direction `WinUI/WebPageWatch.swift` lets a device watch a tab of this PC: WebView2 doesn't tell when a
  page paints, so a very small screencast runs while someone watches and says only that something changed. Its frames are
  answered when the page's next picture is taken, so Chromium stops sending them while the device looks elsewhere.
  While its window is minimized or hidden, or nobody can look at the PC, a paired computer's conversation and rail aren't
  drawn, as with this PC's own; they catch up when it shows again.
- **Command palette.** Ctrl+K opens the Mac's list of commands and tasks over the window
  (`WinUI/CommandPalettePane.swift`), in the main window and a host's. It searches as the Mac's does
  (`CommandPaletteSelection`): tasks first, a paired computer's included, then commands and, in the main window,
  settings. The commands are the ones the window has on Windows (`WinUI/CommandPaletteCommands.swift`), with their
  keys. Arrow keys move, Enter runs, and Escape or a click outside closes
  it and gives the focus back.
- **Find in a conversation.** The find bar (`WinUI/ConversationFindBar.swift`) stands at the top right of a task's
  conversation, a host's task included, with the Mac's count of matches and its order (`ConversationFindModel`).
  Enter and Shift+Enter go to the next and previous match, which scrolls into view and opens the folded turn or
  message it stands in, and Esc closes the bar. Matches are marked in the text with WinUI's `TextHighlighter`
  (`WinUI/FindableTexts.swift`).
- **Korean words stay whole.** WinUI ends a line between any two Hangul syllables and has no setting for it, where the
  Mac breaks between words. Answers, messages, cards, settings, dialogs, mail, calendar, schedules, personal agents, the
  rail, banners and every other label that may take more than one line therefore show their Korean words with U+200D
  (zero width joiner) between the syllables and U+2060 (word joiner) between a syllable and a letter, digit or sign
  (`WinUI/WholeWords.swift`); a word longer than the line still breaks. U+2060 between the syllables too made each of
  them a glyph run of its own and the layout 2.5 times as slow, while U+200D beside a sign draws the sign in the Korean
  font. A paragraph without styles or links is given as the block's `text`, since a block that holds a run is laid out by
  XAML's own formatter, about four times as slow. The marks are in the shown text only: what is copied, found, selected across paragraphs or attached is the text as it was written,
  the block's accessible name too, and a double click chooses the whole word. A mouse drag that starts in the empty
  space beside the messages selects from the nearest text on (`WinUI/ConversationTextSelection.swift`). Such a selection takes work lines, the titles
  of folded work and answered questions with their answers along, as on the Mac; a work line is taken whole, is no match
  for the find bar and still opens by a press. A drag that starts with a double click goes on by words into the next
  text, one that starts with a triple click by paragraphs; within one text WinUI selects by itself. While a screen
  reader is on, nothing is marked. Paths, commands, code and labels of one line show their text as it is. A label whose
  words change later gets them through `WholeWords.show`, never through `text`; a dialog's title and plain content
  through `ContentDialog.keepWordsWhole`, which `place(over:)` calls.
- **A growing answer keeps its texts.** WinUI drops the selection and the press of a `TextBlock` that leaves the page or
  gets a new `text`, and empties the selection when a run changes. A paragraph, heading or quote that is being written
  therefore keeps its block, only the runs that differ are changed (`WinUI/ProseRuns.swift`, `WinUI/MarkdownProse.swift`),
  and the same words are selected again. WinUI widens a selection to the whole text while the text waits for its layout,
  so `TextPositions.select` finishes the layout first. While the mouse button is held on a paragraph, its new words wait
  for the release. The line of a selected command hands its `FindableTexts` on when it is drawn again or leaves the live
  line, so the selection gives the words that stand there now.
- **Long names keep their end.** WinUI cuts a label only at its end, where the Mac cuts paths, addresses and names in the
  middle. Such a label of one line (`WinUI/MiddleLabel.swift`) shows its text whole while it fits. When it doesn't, two
  pieces stand in its place: the first is cut at its end and the second shows the file or folder name, or the last
  letters, in at most about two thirds of the room. It measures that room itself, so a page sets no width for the end. The
  whole text stays the accessible name and, where nothing else on the row says it, the tooltip of a cut label. The live
  work line, whose light runs over one text, paths of two lines and menu items are still cut at the end.
- **Counting digits.** Times, counts and percentages that change or stand below each other ask for the font's tabular
  digits (`ConversationStyle.steadyDigits`), as the Mac's do.
- **Suggested tasks.** Tasks an agent suggests stand in the turn as the Mac's card (`WinUI/TaskSuggestionCard.swift`):
  a click on one shows its prompt, Start starts it, Do it here sends it to this task, and Options
  (`WinUI/TaskSuggestionOptionsFlyout.swift`) chooses the harness, account, place, model and permissions first. What
  each does and says is the Mac's (`AppModel.taskSuggestionActions`, and `RemoteHostModel.suggestionActions` for a
  host's task, whose host starts it). A started one opens its task.
- **Sign-in.** Each harness keeps its own login, and Yardlet runs its own sign-in and reads the result
  (`WinUI/HarnessSignIn.swift`). New task says when the chosen harness's account reads signed out and offers Sign
  in, by the reading the Mac's new task uses, and a turn that failed for its sign-in offers it too. Codex signs in in
  the browser as a Codex client starts it (`Account/CodexBrowserSignIn.swift`): its App Server's
  `account/login/start` hosts the callback and answers with the address Yardlet opens, and `account/login/completed`
  says how that login ended; **Continue in browser** opens that address again. Every other harness, and a Codex whose App Server starts no browser sign-in, runs its
  sign-in command (`HarnessAccountBroker.loginCommand`) in a pseudo console with no window
  (`Platform/Windows/WindowsSignInSession.swift`), 240 columns wide so that long addresses keep their line. What it
  prints is read as on the Mac (`Account/AccountLoginOutput.swift`), and also the addresses behind its links: where the
  account's note stands, the person sees the stage, the code with **Copy sign-in code**, **Continue in browser**, which
  opens an `https` address again only when pressed, **Show CLI details** and Cancel. The details
  (`WinUI/SignInDetails.swift`) are a dialog with the terminal; it opens by itself once, when the CLI asks for something
  Yardlet doesn't type and the person has pressed nothing since the sign-in began. Tab and Esc belong to the CLI while it
  runs; Ctrl+J, or the key chosen in its place, moves from the terminal to the dialog's buttons and back, and Tab goes
  past it. A screen reader hears each stage once, without the code. Hiding it leaves the sign-in running. Cancel and quitting end the console and the CLI's own
  processes, and leave a program with windows that it opened, such as the browser (`WindowsConsoleTree`). Nothing the CLI
  prints is logged or saved; after a failure it can be read until the next sign-in. The CLI opens the browser itself, and
  the login is read again once the CLI ends, or while it runs for one that stays open after signing in (Antigravity, Pi),
  which Yardlet then ends; that reading rests while nobody can see the screen, and comes once a minute after ten
  minutes. When no pseudo console can be opened, the command runs in a console window of its own
  (`Platform/Windows/WindowsSignInConsole.swift`), as installs do. Whether the Antigravity CLI is signed in is read from Credential Manager, where its keyring library
  (go-keyring, as on the Mac) keeps the generic credential `gemini:antigravity`; only whether it exists is asked.
  Settings › Harness Accounts (`WinUI/HarnessAccountSettings.swift`, `WinUI/AccountRows.swift`) is the Mac's account
  list (`AccountListProjection`'s manage mode): search, the harness filters, accounts grouped by login with their
  limits, and each row's menu. **Add account** and the accounts found on the PC (`WinUI/AddAccountDialog.swift`) work as
  the Mac's do, over the same `AccountAddition` and `AccountHomeSharing`. **Choose account…** in a task's title and row
  menus opens the same rows for that task (`WinUI/TaskAccountDialog.swift`, the switch mode; a paired computer's task
  reads that computer's accounts; without another account the dialog offers Manage accounts), and a change that waits shows above the composer and in that dialog with Cancel
  (`WinUI/AccountMoveLine.swift`). While the change is made both say "Moving to <account>…" without Cancel, and so does
  a limit card in the place of its buttons. A row whose account is signed out and deleted has a ring in the place of its
  menu until that ends. Up and Down move between the accounts that can be chosen there, Enter chooses, and a
  row that can't be chosen says why under the pointer. Signing out asks first and runs the harness's sign-out command
  (`HarnessAccountBroker.logoutCommand`) in a console as signing in does. How a Claude folder is linked and
  deleted on Windows is in PROVIDER_CONNECTIONS.md ("Links and deletion on Windows").
- **Harnesses.** Settings › Harnesses (`WinUI/HarnessSettings.swift`) lists the harnesses the Mac's page would
  (`HarnessCenterListingProjection.installs`), with search, the Installed and Not installed filters, and a page for each
  with its accounts, runtime, version and **Choose…**. **Install…** (`WinUI/HarnessInstaller.swift`) runs the vendor's
  Windows installer in a terminal window, as described in PROVIDER_CONNECTIONS.md ("Installing on Windows"). A program
  that extends `Path` changes only what Windows keeps in the registry, not the environment of apps that are open, so the
  app adds the folders kept there to its own `Path` whenever it looks for a harness or starts one
  (`Platform/Windows/WindowsSearchPath.swift`): a harness installed while Yardlet runs is found without a restart.
- **A task's harness settings.** **Harness settings…** in a task's title menu, where the Mac has it in ⌘K, opens the
  Mac's sheet as a dialog (`WinUI/TaskHarnessSettingsDialog.swift`) over the same `HarnessSettingsSheetProjection`: the
  harness's controls, and its skills and plugins with their switches (PROVIDER_CONNECTIONS.md, "Skill and plugin
  switches"). Left and Right switch its sections. Sending `/plugin` in a Claude Code task and an error card's Harness settings button open it too. A
  permission mode that asks first asks inside the dialog, as Windows shows one dialog at a time. A paired computer's
  task does not have it.
- **Token usage.** Settings › Usage (`WinUI/TokenUsageSettings.swift`) is the Mac's page (docs/TOKEN_USAGE.md), its
  texts, scales and colors shared in `Presentation/TokenUsagePresentation.swift`, and today's line stands in the
  sidebar's account menu and the notification area menu. "Where it went" adds sixty rows with each press of Show more,
  where the Mac shows all of them, and Show less goes back to six. Counting starts with the app, reads the same transcripts and
  keeps its counts in the app's data folder. Windows doesn't delete a database that is open, so turning counting off
  closes it first, and a start with counting off deletes what is left. For FSEvents there is `Platform/Windows/WindowsFolderWatcher.swift`: one
  thread waits on `ReadDirectoryChangesW` for every folder and reports the changed files two seconds later. Windows
  records a change to a file only once the program writing it closes it (seen on a PC), and Codex keeps its rollout
  files open, so once a minute the thread also compares the sizes of the `.jsonl` and `-wal` files changed within two
  days, asking for each file itself (`GetFileAttributesExW`), whose size is current while the folder's listing is not.
  It knows these files from what Windows reports and from a walk through every folder at the start, every ten minutes
  and after reports were lost; a walk each minute cost more than all else a quiet app does. A folder that can't be
  watched is still walked through each minute. The handle of a watched folder goes with it when it is renamed, so the
  thread also compares, once a minute, which folder stands at its path.
- **CLI updates.** Settings › CLI Updates (`WinUI/CLIUpdateSettings.swift`) and the updates themselves are the Mac's
  (`CLIUpdateCenter`). `CLIInstallDetector` tells the Windows installs apart by where the program is. A `.cmd` that is
  npm's shim is a global package: npm installs its newest version with `--prefix` set to the shim's folder, so the copy
  the app runs is the one replaced, and the earlier version Yardlet keeps is the shim with its package, which run from
  any folder. Claude Code, Grok Build and Antigravity from their own installers are one `.exe` that their `update`
  command replaces, so Yardlet keeps a copy of it, and Hermes updates without one, as on the Mac. Codex's own installer
  and WinGet installs count as installed by hand, so the page says to update them yourself. Windows does not let a
  running program's file be replaced, and a harness can also run outside Yardlet, in a terminal for example, so an
  update waits while a program it would replace is running (`Platform/Windows/WindowsRunningPrograms.swift`). Claude
  Code's updater moves the running file aside instead, so its update waits only for Yardlet's own tasks. Just before an
  update starts Yardlet looks again whether such a task has started or automatic updates were switched off. When the
  version can't be read afterwards, nothing is called up to date, and a version that fails its check then is tried once
  more at the next check. An update that
  Yardlet's end cut off leaves its mark in the records (`CLIRunningUpdate`), written to disk before the update starts.
  The next start checks that CLI as after an update, before it continues or schedules anything, and goes back to the
  kept version when it is broken; when the CLI can't even be found any more, the kept files go back to their place. A notice below
  the main window's content says when Yardlet went back to an earlier version. The other notices there are the Mac's
  (`WinUI/WindowNotices.swift`): an error from the last action or from a file Yardlet couldn't read or save, drafts that
  couldn't be saved or restored, with Retry, and what an archive or worktree change did. A
  copy of the app that a check runs in the background (`QABackground`) does not start updates by itself.
- **Notifications.** The engine decides when to notify by the Mac's rules (`AppModel+SystemNotifications.swift`): a
  task that waits for an approval, finished a turn the person asked for, or failed, while no main window in use
  shows it. `Platform/Windows/WindowsNotifications.swift` posts them as the Windows App SDK's app notifications:
  while a Yardlet window is in front only the ones that ask to (`SystemNotification.showsWhileActive`), such as an
  approval of a task no window draws; an approval's with "Allow once", withdrawn once its request is answered,
  and a click brings forward the main window that shows its task, or else the one used last, which then shows it
  (`Platform/Windows/WindowsApplicationAttention.swift`). A paired computer's tasks notify, count and stand in the
  tray menu by the same rules (`AppModel+RemoteHostNotifications.swift`); their click opens that computer's window and leaves the main one as it is.
  While the person has a paired computer's task in the front window and used this PC in the last two minutes
  (`GetLastInputInfo`), Yardlet tells that computer (`WinUI/RemoteHostPresence.swift`), which then holds back its
  pushes to phones. Whether they show is the person's switch in Windows'
  Settings › System › Notifications, which the app reads; Windows asks no permission first. Settings › Notifications says
  which it is, with a button that opens Windows' page, and holds the Mac's choices: when a finished turn notifies,
  approvals, questions, and the sound. The sounds are Windows' own (`ms-winsoundevent:Notification.IM` and the like), so
  they follow the person's Windows sound scheme. A new approval while
  Yardlet is behind flashes the main window's taskbar button until it comes forward, as the Mac bounces its Dock icon;
  with that window in the notification area, another window's.
  The count of tasks that need the person, which the Mac's Dock badge shows, is an overlay icon on the button of every main
  window and every host's window
  (`ITaskbarList3::SetOverlayIcon`, `Platform/Windows/WindowsTaskbarBadge.swift`): the number in white on a red disc,
  with the count as its spoken description. Windows' Settings › Personalization › Taskbar decides whether it shows.
  An app without a package registers at launch (`AppNotificationManager.Register()`), which writes its entry under
  `HKCU\Software\Classes` (`AppUserModelId` and the click's COM activator under `CLSID`) and takes its name and icon
  from its Start menu shortcut, else from its executable; removing the app calls `UnregisterAll()`, which removes the
  entry ("Installing and updating the Windows app" below). A click after the app
  quit starts it through that COM activator, straight from its executable with `----AppNotificationActivated:`, and
  the Windows App SDK keeps that first click for `AppInstance.GetActivatedEventArgs()` rather than sending the event
  (`Platform/Windows/WindowsNotificationLaunch.swift` reads it once the app has registered); the task opens when the
  task index is read, as on the Mac. The Windows App SDK offers app notifications only to a process that is not
  elevated (`AppNotificationManager.IsSupported()`, confirmed in its source), so Yardlet run as administrator shows
  none, nor does the app on a GitHub Actions runner, whose processes run elevated (its event log says
  `notifications: not supported`) unless the install check opens it at medium integrity.
- **Work at launch.** Once the task index is read, the Windows app starts the same background work the Mac app does
  (`Platform/Windows/AppModel+WindowsStartup.swift`):
  - continuing work cut off by a quit or update
  - watching whether the computer has a network (`Platform/Windows/WindowsNetworkWatch.swift`: a route out, as Windows tells of
    route and interface changes), so a task whose connection was cut continues once it is back instead of spending its tries
  - the memory saver
  - the Claude context limit preference
  - the daily routing evaluation, off unless turned on, kept in `evaluation` under the storage folder
  - scheduled tasks and moves to accounts with room, after the newest harness runtimes are found
  - linking tasks started in the Claude app, and following the provider session lists

  Closing or hiding the main window, or ending the Windows session, writes drafts, task workspaces, splits, pending
  state files, kept agent runs and preferences to disk, as the Mac app does when it quits. Closing the window to quit,
  or ending the Windows session, first records the work in progress for the next launch to continue, with an update as
  the reason when one is downloaded and installs without another question. Memory pressure is how much physical memory Windows says is
  left (`Platform/Portable/WindowsMemory.swift`, `GlobalMemoryStatusEx`), at Chromium's limits: a warning below 1000 MB
  and critical below 400 MB. The memory saver looks once a minute, and Windows' own low memory notice is not used, since
  it comes only when a few tens of megabytes are left.
- **Notification area.** As the Mac app keeps running in its menu bar, the Windows app keeps an icon in the
  taskbar's notification area (`Platform/Windows/WindowsTrayIcon.swift`): `Shell_NotifyIconW` on a hidden window of
  its own (class `YardletTrayWindow`), with the tooltip Yardlet and the Mac menu bar's mark: the light parts of the
  executable's icon, else of `Yardlet.ico` beside it, cut from the dark tile to fill the slot less an eighteenth,
  in white on a dark taskbar and black on a light one (`SystemUsesLightTheme`), or in the text color of a contrast
  theme (`Platform/Windows/WindowsTrayMark.swift`); the whole icon where no mark can be cut out. It is drawn at the
  small icon size for the scale of the taskbar's monitor, and again when the colors or that scale change or Explorer
  starts again. A click brings the main window forward as it was left, and marks its task read if it finished while
  hidden; a right click opens a Win32 menu, dark when Windows' apps are (`WindowsColorMode`, with the two unnamed
  functions of `uxtheme.dll` other programs use for it, as Windows has no documented way), built from the same projection
  as the Mac's menu bar item (`AppModel.menuBarMenu()`, `WindowsTrayMenu`): running, unread, pinned and recent tasks,
  usage, New task, Open Yardlet and Quit Yardlet, and choosing a task opens it as a notification's click does. Where the
  Mac's row has a mark for the task's state, this one has its words before the project, unless the section's title says it
  already, and an account's reset times, which the Mac shows on hover, stand in a line under it. Windows runs a message
  loop of its own while a menu is open, so a timer on the icon's window runs the main queue meanwhile
  (`XamlApplication.runMainQueue()`): tasks go on, and the usage lines change in the open menu once the check that opening
  it started has ended. The
  icon is added again when Explorer restarts (`TaskbarCreated`) and removed when the app quits. While the icon is
  shown, closing the last main window hides it and the app keeps running, with its tasks, the remote and its schedules;
  the window comes back from the icon, a notification's click, or New task. Each main window's `WM_CLOSE` is caught by
  subclassing its window procedure, which is put back when the window is destroyed. Quit Yardlet, and a close while
  the icon is off or could not be added, quit through `WinUI/AppQuit.swift`: while local tasks work, a dialog in the
  main window names the ones that stop and the ones that continue when Yardlet opens again, in the Mac's words
  (`QuitConfirmation`), and Cancel keeps the app as it was. An enlarged picture gives way to it, and so does
  an open question of words alone, which is answered as Cancel would; a dialog with anything to fill in or choose stays,
  and quitting asks once it is closed. It also names what idle tasks still run in the background
  (`backgroundWorkQuitEnds`: Claude Code's background commands and agents and a task's servers; Windows also asks Codex
  for its background terminals, for at most a second). Waiting for tasks to finish (Restart When Tasks Finish) does not
  wait for these, since a server may never end. Then the work in progress is recorded, the window hides, and
  the model shuts down as on the Mac, for at most five seconds, before the process ends. Windows signing out or shutting
  down (`WM_QUERYENDSESSION`) never waits for a question; when the session ends (`WM_ENDSESSION`) without a close, the app saves the window's place
  and the paired hosts' unsent words and removes the icon; hiding the window to the icon saves them too. A downloaded
  update waits for the next start then (one of another major version, for the person): Windows would end the updater in the middle of its work. The same window procedure passes sleep and wake (`WM_POWERBROADCAST`,
  `PBT_APMSUSPEND` and `PBT_APMRESUMEAUTOMATIC`) to `RemoteHostDirectory.pauseAutoConnect()` and `wakeAutoConnect()`; on
  computers with Modern Standby Windows sends these only to a window that asked (`RegisterSuspendResumeNotification`). Choosing a task or New task from the menu or a notification moves
  the window through the engine's shared selection (`SplitStore`, `AppModel.taskSurfaceRevealRequest`), as on the
  Mac. The icon follows the Mac's
  Show in menu bar preference (`MenuBarPreference`), on by default, as Settings › General › Show in notification area.
  It does so wherever the preference changes, from an agent or a paired device too, and stays while every window is
  hidden, as it is then the only way back.
- **Language.** The app's words follow Windows' display language, as WinUI's own controls do. Foundation outside
  Apple's platforms looks for the preferred languages only in `AppleLanguages`, which nothing writes on Windows, so
  it answered in English on a Korean Windows while WinUI drew Settings and its switches in Korean (seen on a PC).
  A bundle made from a `.lproj` folder searches the same list, so `L10n` (`Localization.swift`) asks Windows for the
  user's display languages (`GetUserPreferredUILanguages`), chooses the bundle's localization they name, and reads its
  `Localizable.strings` itself. A language chosen in Settings › General › Language (`AppLanguagePreference`) takes the
  place of Windows' at the next launch; `L10n` reads it from `UserDefaults.yardlet`, since Foundation would look for it
  only in the standard preferences. The QA event log's `language:` line says which it chose. While the
  chosen language isn't the shown one, that row has the Mac's Relaunch: Yardlet quits as it does from the tray, asking
  first while tasks work (`AppQuit.restart`), and starts itself again once its windows and its link window are gone
  (`Platform/Windows/WindowsRelaunch.swift`); in a copy that updates itself, the package that waits
  when Yardlet ends decides which of the two opens it (`AppQuitPlan`): the update's own restart when that package was handed over, and
  Yardlet itself, as it was, when none waits, it is left for the person or it could not be handed over.
- **One copy per data folder.** On the Mac, opening Yardlet again brings the running app forward. Windows starts another
  process instead, which would write the same task index, run the same schedules and continue the same interrupted
  tasks as the first. So the first thing a start does after Velopack's hooks is claim its data folder
  (`Platform/Windows/WindowsSingleCopy.swift`): a named mutex the main thread keeps until the process ends, which
  Windows gives to the next one also after a crash. When another copy has it, the start asks that copy to come forward
  (`WM_COPYDATA` to its message-only window, the way a link is handed over) and ends. A copy that is still starting or
  closing has no such window: the start waits for it, and goes on by itself once that copy has ended. When nothing
  answers for four minutes, longer than a first start may take to put the Windows App Runtime in place, or the window
  is there and does not answer for ten seconds, the start never opens the data a second time: a system message box says
  that Yardlet is already running and does not answer, and that it can be ended in Task Manager. Retry waits ten
  seconds more, Cancel ends the start; the other copy is left alone. While that box stands (on a thread of its own) the
  start goes on trying every second: once the other copy answers or has ended, the box closes itself and the start goes
  on, so a Yardlet that was opened while nobody was at the PC doesn't stay behind a question. When Windows can't make the mutex at all, only a
  copy whose window is there counts as another one, and otherwise the app opens. A copy that runs with administrator rights can't be reached from a normal start, which Windows
  refuses the mutex: if that copy doesn't end within ten seconds, the start says so in a message and ends. Copies with
  another data folder (`LOCALAPPDATA`), as the checks use, are left alone.
- **No system error boxes.** Windows stops a program with a box of its own when a drive has no disk in it or a DLL is
  missing, until somebody presses OK, and a program passes that on to everything it starts. An agent's command would wait
  for a person behind such a box. The app turns those boxes off at its start (`Platform/Windows/WindowsErrorBoxes.swift`),
  whoever opened it, so such a command ends at once with its error code (0xC0000135 for a missing DLL). Reports of
  crashed programs stay as Windows has them. The task's terminal and a sign-in's own console start with
  Windows' own setting (`CREATE_DEFAULT_ERROR_MODE`): the box is the only thing that names the missing DLL to the person
  who sits there.
- **Reading the saved tasks.** `AppModel.restoreIndex` (every platform) reads the index, the shown tasks' transcripts
  and the queues, and then lists the tasks, which is when the window appears filled. The other transcripts follow in
  small groups off the main thread. Until its turn comes, a transcript is read the moment something needs it
  (`Store/TranscriptBuilderTable.swift`), so nothing is added to or saved over one that hasn't been read. Restart
  continuations, schedules, remote control and the following of session lists wait for all of them; the agents' own
  titles are read last, beside that work.
- **Reading place.** Where a task's conversation was scrolled is saved in the Mac's bookmarks
  (`TaskWorkspaceState.transcript` and `codex`: the row at the top and how far into it) whenever the page comes to rest,
  and `WinUI/ConversationTimeline.swift` returns to it at the first opening after a start. A conversation left at its end
  opens at its end.
- **Time zone.** Foundation on Windows names the current time zone from `GetTimeZoneInformation`'s `StandardName`
  (confirmed in swift-foundation's source), which Windows writes in its display language, while ICU maps only the
  zone's registry name (`Korea Standard Time`); on a Korean Windows `TimeZone.current` was GMT, and a chat started at
  07:22 in Seoul got the day before's folder (seen on a PC). Before anything reads a time, the app asks the system's
  ICU (`icu.dll`, Windows 10 1903 and later) for the zone Windows is set to (`ucal_getHostTimeZone`, `Asia/Seoul`)
  and has Foundation read it again from `TZ`, which names it only for that read, so no program the app starts inherits
  it (`Platform/Windows/WindowsTimeZone.swift`). It asks again when Windows says that the time or a setting changed
  (`WM_TIMECHANGE`, `WM_SETTINGCHANGE`). A `TZ` already set is left as it is. The QA event log's `time zone:`
  line says what Foundation reads; the window check sets Windows to Seoul's zone and needs `Asia/Seoul`.
- **Staying awake.** While a task works, or waits for an approval a paired phone can give, `WindowsWorkActivity` holds a
  power request for the system (`PowerRequestSystemRequired`), so the computer does not go to sleep on its own; the
  display can still turn off. Settings › General › Tasks › Keep the screen unlocked while tasks work, off by default as
  on the Mac, adds one for the display. On battery under 20% that one is let go, with a notification, until the computer
  is on power again. Both show in `powercfg /requests` and end with the app. The notification area's menu says that the
  screen is kept on and can turn it off. They cannot stop a lock an organization's inactivity limit asks for, a closed
  lid, or the sleep Windows starts on battery on computers with Modern Standby.
- **The settings page.** The list of sections and the page beside it have the Mac's measurements (`SettingsMetrics`,
  `WinUI/SettingsNavigation.swift`): a 220-point list grouped as Personal, Integrations and Harnesses, and an 18-point
  page title. The Yardlet Account stands above the list with a page of its own. A page can keep its head and foot in
  place while the rest scrolls (`SettingsPage` in `WinUI/SettingsPageFrame.swift`): the shortcuts, the accounts and the
  harnesses do. Its search is the Mac's (`SettingsSearch`), over the settings that have a row in the Windows app: each
  panel names its rows by the setting's id (`places`), and a setting without one is not found. Opening a result scrolls
  to its row and tints it for two seconds; Windows' Animation effects setting off leaves out the scroll and the fade.
  Up and Down move through the results, or the sections while the search is empty, and Escape clears it.
- **Task settings.** Settings › General › Tasks draws its rows from `YardletSettingCatalog`, as the Mac's does
  (`WinUI/CatalogSettingRows.swift`): the send shortcut, messages sent while a task works, next message
  suggestions, the context limit for Claude Code tasks, idle compaction, whether a new pull request offers to fix its
  failing checks, whether the servers a task starts are shown, continuing after a restart, and keeping the screen unlocked. The terminal's rows stand below them
  in a group of their own. `YardletSettingCatalog.withoutEffectHere`
  names the settings the Windows app doesn't follow, now only MCP Code Mode; they have no value there, so Settings, the agents'
  `list_settings` and a paired phone leave them out. A setting leaves that list with the feature it belongs to.
- **Next message suggestions.** The empty message box of a task, and of a paired computer's task, shows the suggestion
  in place of its placeholder (`WinUI/ComposerSuggestion.swift`), on two lines at most. Tab or Right puts it in the box
  with the caret at its end; neither sends it. The rules are the Mac's (`TaskComposerDraft.shownNextMessageSuggestion`).
  A screen reader hears the box by its usual name, with the suggestion and its key as the help text.
- **No console windows.** The release app is a windowed program with no console, and Foundation's `Process` passes
  `CreateProcessW` no `CREATE_NO_WINDOW` (confirmed in its source), so each console program the app started, a
  harness's node or Git, opened a console window of its own, in Windows Terminal where that is the default terminal
  (seen on the CI runner). At launch the app makes a console with no window for those programs to share
  (`Platform/Windows/WindowsConsole.swift`, `AllocConsoleWithOptions` with `ALLOC_CONSOLE_MODE_NO_WINDOW`, Windows 11
  24H2 and later); a Windows without that call keeps the console windows.
- **Another computer's Yardlet.** Connect to another computer, a group of Settings › Remote, pairs with the link a host
  copies in Settings › Remote, as File › Connect to Mac… does on the Mac (docs/REMOTE_PROTOCOL.md, "Yardlet as a
  client"), and lists the paired computers with Open and Remove…, which forgets the host and asks it to forget this
  computer when it can be reached. `WinUI/RemoteHostWindow.swift` opens each paired host in a window of its own, as the
  Mac's host window: its title the host's name with how it is reached beside it (`RemoteConnectionText`); the main
  window's sidebar (`WinUI/TaskSidebar.swift`) reading the host's tasks instead of this computer's (`WinUI/TaskSource.swift`,
  over `RemoteSidebarMirror`), with its search, pinned tasks, chats, projects, nesting and marks, whose row, title and
  project menus ask the host (pin, archive, mark read, and rename, delete, mark unread, move to a project, nest, resume and archive a project's
  chats where the host allows them, `RemoteHostModel.taskActions`) and leave out what changes this computer's projects
  and folders; the host at the sidebar's foot with Try Again while it is not connected, Settings… and Remove…
  (`WinUI/RemoteHostFooter.swift`); the chosen task's header (`WinUI/TaskHeader.swift`); an orange line while the host
  cannot be reached, closed its connection or removed this computer, with Try Again, or Remove to forget the host here
  (`WinUI/RemoteConnectionBanner.swift`); and with no task chosen, that the window is connecting or to choose one or
  start a new one; once the host is no longer paired, the window says so. Where the host can start a task, Home heads
  its list and opens New task on the host, as does New task in a project's menu with that project chosen
  (`WinUI/RemoteNewTaskPane.swift`), drawn with the main window's New task pieces (`WinUI/NewTaskParts.swift`, the
  composer card and chips, and the home's lists of the host's projects, whose folders and pull requests are not read
  here): the title names the host's project the task starts in, its name the menu of the host's projects and Chat (no
  project), and the bottom row holds New worktree where the host can make one, the host's harnesses, its accounts in the
  main window's list with the usage the host read and a refresh it makes, new-task settings, and Start. The choices,
  their reading from the host and the start are the engine's `RemoteNewTaskForm`, which the Mac's host window uses
  too; once the host started the task, the window shows it. A choice shows at once, and Enter while the choices are still
  read is kept: the task starts when they are there, unless something was changed or the page left meanwhile. Now holds the host's day and unread mail as this computer's
  does (`WinUI/HomeToday.swift`, over `RemoteHostModel.calendar` and `mailbox`), where the host offers them and allows
  this computer to read them; an event opens the host's calendar. The day is read only while the page is seen, and the
  mail is what the host's mailbox already holds: the page asks for none and marks none as seen. The
  chosen task (`WinUI/RemoteTaskPane.swift`) draws through the main window's `ConversationTimeline` and acts on the
  host as the Mac's window does (`RemoteHostModel.respond`, docs/REMOTE_PROTOCOL.md §15.13–§15.23): a request card
  answers there, an answer that leaves a rule behind on the host asked about first; Retry while the task is idle, Edit
  message under its latest message, which the composer then sends as the host's edit; and the latest limit card's
  actions (`RemoteHostModel.limitNotices`: another account the host lists, continuing at the reset, Resume). The host's
  last error and a missing folder stand over the composer, with what the host refused last. The composer
  (`WinUI/RemoteComposer.swift`) is the task composer's card and chips with the host's settings
  (`RemoteHostModel.railComposerOptions`), where a chosen one shows at once and is taken back with the reason when the host
  doesn't take it (`RemoteSettingPicks`), and Compact, files and pictures sent up as the host takes them
  (`RemoteAttachments`), a pasted picture as a file where the host's agent takes files and no pictures, the host's queue
  with the actions it offers for each message (`RemoteQueuedRow`), queue or steer and Stop while a turn runs, and a
  slash command the host runs from elsewhere when typed. The commands are read again each time their list opens, by "/"
  or from "+", one read at a time, and the list keeps its rows and its chosen row until the answer comes
  (`RemoteTaskCommands`); each task's words are kept in the host's cache folder (`RemoteComposerDrafts`). A message
  stays in the box until the host has it. The box is emptied in the same step as the draft, before another Enter can be
  read, and Enter takes the box's words over the draft's only when the person typed them since (`ComposerCard.settle`);
  a second Enter then finds nothing to send. Sending belongs to its task (`RemoteComposerTasks`): while one uploads, the
  host's other tasks can send, and what the host refused stands under the task it was for. Both New task pages, whose words also stay until the task is there, follow
  the same rule. A queued message, Retry, a suggested task, a connector and a pull request's buttons that were pressed
  are dimmed or off until the host has answered and the change has come (`RemotePresses`), and a request card until its
  answer is taken or refused. A handoff's card offers Show Tab, which shows the
  tab in the side panel (`RemoteBrowserPane`). The client is the
  engine's `RemoteHostDirectory` and `RemoteHostModel`; `Platform/Windows/WindowsRemoteClientKeys.swift` keeps each
  host's key in Credential Manager and the list and cache under `%LOCALAPPDATA%\Yardlet`. A host is found on the
  network with Windows' own DNS-SD (`Platform/Windows/WindowsHostDiscovery.swift`), and reached there, at the direct
  addresses it named, over Tailscale too, and through its relay. The question for its address (`DnsServiceResolve`) is
  cancelled only after its start has returned, and always once it is answered: cancelled during the start, Windows goes
  on asking, and the next answer ends the app; not cancelled, it asks for as long as the app runs.
  A host's
  sidebar is drawn again only when what it shows changes, not as a task's marks and times change while it streams.
  In the main window's sidebar its rows have the same card on hover as this computer's, with the host's name where a
  folder would stand, and its pull request stays in the rail while the host is away. New Task on a host that takes no
  tasks says so, or that it is still connecting, under the choice of computers.
  Settings… there, Ctrl+comma, the command palette and Host settings… in the main window's sidebar show the host's own
  settings in place of its tasks (`WinUI/RemoteHostSettingsPane.swift`, docs/REMOTE_PROTOCOL.md §15.36): General,
  Browser, Yardlet Instructions, CLI Updates and Usage, with the settings page's own rows over the host's values
  (`SettingRowSource`), its section list and search. A change that asks every time asks in a dialog first, and without
  the permission every control is disabled under a line that says where to allow it. While the host is away, a line under
  Yardlet Instructions says that the text is saved only once the host is back. A text the host refuses stays in the
  box with the reason and isn't sent again; when the host's own text changes meanwhile, the settings ask as they do
  after a time away. Changing it sends the new one, and closing the settings brings back the
  host's. With a host that offers no
  settings, Ctrl+comma opens this computer's in the main window. Accounts and Harnesses (§15.37) are the settings
  page's own views over the host's account and runtime stores: they choose the account for new tasks, automatic
  assignment, the usage-limit switches and a runtime the host found, and leave signing in, adding and removing to the
  host. Connectors turns a host's connectors on and off, adds, reconnects, disconnects and removes them
  (docs/CONNECTORS.md, "Connecting from a remote desktop"), and the host's mail and calendar open it. These two show that
  the host's accounts are being read, or why they couldn't be with Try again, before they say that there are none. The menu at
  the sidebar's foot lists the host's accounts with what their limits have left, and today's tokens.
- **Several computers in the main window.** The app starts `RemoteHostDirectory`'s automatic connections at launch
  (docs/ARCHITECTURE.md, "Several computers in one sidebar"). With no paired computer the main window's sidebar is
  the single-machine sidebar above, unchanged. With one or more, `TaskSidebar` draws `MultiHostSidebarProjection`:
  Home, Search and Pinned stay on top, a paired host's pinned rows and search results carry its name and are dimmed
  while it is offline, and a search lists every host's matches in one list. Below them come This PC, with this
  computer's name under it, then each paired host (`WinUI/SidebarHosts.swift`): its mark, name and a dot (green
  connected, orange reconnecting, gray offline), under the name Reconnecting…, Offline or Offline · Auto-connect off
  while it isn't connected (`MultiHostSidebarProjection.Section.connectionNote`), while connected how many of its tasks
  need attention or else how many are unread, and a heading that collapses it. On hover the heading shows New task, where the host is connected and can start one, and
  a menu: This PC's opens Settings; a paired host's has Host settings…, Open in new window, which keeps the host's own window
  (`WinUI/RemoteHostWindow.swift`), Reconnect while it is not connected, Connect automatically
  (`RemoteHostDirectory.setAutoConnect`), and Remove computer…, which asks first, closes the host's window, leaves its
  task for Home and forgets it. An offline host starts collapsed; unfolded, it offers Offline · Reconnect and lists
  its last tasks dimmed. A connection that is gone for less than half a second changes nothing in the sidebar, the
  composer, the new-task page, the buttons of a turn, of Files, Review and the archive (`RemoteHostModel.looksConnected`), nor the words under the name in
  the host's own window (`shownConnection`), nor does a shell or the browser panel say that it connects. A new task started in it goes
  out once the line is back, and an answer to a question that wasn't taken opens its card again
  (`CodexUnsentReplies`). The section in the sidebar, the count on the taskbar and the bar over the conversation, which
  would move what stands around them, wait seven seconds (`isLongAway`), so that the first try, after five, can bring the
  line back before; a host that says why it goes is shown as away at once. What is pressed for a task in the list or for a
  schedule meanwhile waits as long and goes once when the line is back (`requestOnceBack`). A host
  that couldn't be reached stays offline there while it is tried again on its own (`RemoteHostModel.listedConnection`);
  Reconnect shows the attempt. While a host isn't connected, its tasks' menu shows Pin, Rename…, Choose account…, Mark as
  read or unread, Archive and Delete task off and leaves out moving, their keys do nothing, and so do a project's Pin and
  Archive chats (`TaskSource.reachesTasks`). What a host refuses from its rows is told, with its name, in a line at the
  window's foot that can be closed (`WinUI/HostRefusals.swift`), and that the host can't be reached only until it is back, or on the host's page when that is shown. The host's own window
  has the same line for while its mail or calendar is shown. Which of a host's projects are folded in the main sidebar is
  kept until the host is unpaired (`WinUI/SidebarFolds.swift`). A host without tasks says No tasks yet. Connect another computer… at the end opens Settings at the connection link. A paired host's
  task opens in the main window (`WinUI/RemoteHostDetail.swift`, the host window's banner, task pane, composer and
  New task, which both windows share with one `RemoteComposerDrafts` per host), its header naming the host with its
  dot beside the harness. Each view keeps its own choice of task: the host's window follows `RemoteHostModel.selection`
  as on the Mac, while the main window shows its task with `RemoteHostModel.showTask(_:in:)`, as the Mac's inline task
  does, so the same host's task can be open in both and choosing one in either window leaves the other where it was;
  a task started or opened from New task opens in the window that showed it. A host's task that ends while it is shown in
  the window in front is marked read, one that ended behind other windows when its window comes forward. While Mail,
  Calendar, Scheduled tasks or Settings covers the task it stays unread and notifies as usual, and its notification
  brings the task back in the host's window. After a reconnect the turns already loaded stay, so the place in a long conversation is kept. An older page is asked for two screens before the top (`TranscriptTopLoading.reach(ahead:)`), once for each stroke of the wheel, a key or the scroll bar, and at the top a ring in the free space above the first turn shows while one is on its way. A host stops sending a conversation that no window has shown for 30 seconds, or whose windows were all covered, minimized or behind the lock (`WinUI/RemoteHostSight.swift` looks every 10 seconds); it catches up the same way when it can be seen again. A project's New task on hover is hidden while its host is offline or cannot
  start one. When the host drops, the task stays open under the reconnecting banner with its unsent
  words and queue. A message whose answer was lost with the connection is asked for again with its ID once the host is
  back (`RemoteHostModel.sendMessage`), within a minute of the press, sleep counted, while its words are as they were and
  only with a host that knows the ID (`clientMessageIds`); a line that says nothing for five seconds after the press is asked. New task shows Start on with This PC and each paired host (`MultiHostSidebarProjection.newTaskHosts`),
  a host that cannot take a task shown off with the reason; choosing a host, or a host heading's New task, opens that
  host's New task in place. A host's window no longer closes its connection when it closes, since the sidebar follows
  every paired host. While the pointer is over the list, a host's tasks and projects keep their places as this PC's do.
  A task command such as Archive that comes within a double click's time after its task left the list or the window is
  not given to the task that took its place. Removing a host from its window, from the sidebar, or from Settings, or its pairing ending,
  closes its window and clears what the main window held for it.
- **Keyboard shortcuts.** The keys of the window, the message box, the terminal, the browser panel, the image viewer, mail,
  the find bars and the command palette come from one table (`WindowsShortcut` in
  `Platform/Windows/WindowsShortcut.swift`), and so do the keys shown in tooltips, menus and the command palette. Enter, Esc
  and the keys that move through a list stay Windows' own; `WindowsFixedKey` beside the table names them for the list's last group. Settings › Keyboard shortcuts changes the keys as on the Mac: it
  asks before it takes a key from another command, and refuses keys Windows, a text box or a fixed key of the same place needs. The image viewer has no text
  box, so it also takes a key without Ctrl or Alt. The changes are kept on the PC under
  `YardletWindowsKeyboardShortcuts`; the Mac keeps its own. Two places may share a key by default, such as Ctrl+T in the
  window and in a page. A flyout stands outside the window's own tree, so a key of the window pressed in one closes it first
  and then does its work (`WinUI/FlyoutKeys.swift`); in a flyout of a dialog it does nothing.
- **Settings.** Settings, at the foot of the sidebar, lists its sections on the left as Windows' own Settings app
  does (`WinUI/SettingsPane.swift`): General (Language, Show in notification area, Launch at login for an installed
  copy, Mailbox, Calendar, the version with Check for Updates and the automatic check, the
  anonymous usage count, the tasks' and the terminal's settings), Appearance
  (theme, interface size, colors, interface font and code font), Keyboard shortcuts, Notifications, Yardlet
  Instructions (its switch, the text added to the tasks Yardlet starts or
  resumes, and the daily evaluation, `WinUI/YardletInstructionsSettings.swift`), Connectors (docs/CONNECTORS.md, "7. UI"),
  Browser, Passwords where the WebView2 Runtime was there at the start, Remote, Harness Accounts, Usage, Harnesses and
  CLI Updates, in the Mac's order, with the section's title over its page. It
  opens on the section shown last. Each page draws related settings together in one box with a divider between rows.
  Yardlet Instructions keeps its text in `instructions.md` under `.yardlet/instructions` in the home folder, as the
  Mac does, saved with `\n` line endings although the text box ends its lines with `\r`. The page follows changes made
  elsewhere, by a paired device or an agent's `update_setting`, and a finished evaluation; Open Report opens the
  report in the app Windows chooses for `.md`, else shows it in File Explorer. Each task gets the text, and the
  evaluation's routing advice while the evaluation is on, when its runtime starts.
- **This computer's tasks elsewhere.** Settings holds Settings › Remote as the Mac's
  (`WinUI/RemoteSettingsPane.swift`): Allow remote connections, off until turned on and then served on the same
  network and over Tailscale by a listener on every interface at port 47616, advertised with DNS-SD, and through the
  relay; the paths a device can take now; a phone's request to link through the account (docs/REMOTE_PROTOCOL.md,
  "12.1 Linking through an account"), its name and six-digit code with Decline and Allow, above the pairing, as the
  Mac's card; pairing with a QR code (Swift QR Code Generator), each module a whole number of the screen's pixels and
  at least four, with four modules of white around it, so a camera finds even edges at any display scale, and Copy
  link, which keeps the link
  out of the clipboard's history and off other devices; and the paired devices with their permissions and Remove. The
  remote is the engine's `RemoteControlService`, as on the Mac. `Platform/Windows/WindowsRemoteHost.swift` keeps its
  keys in Credential Manager and its devices and audit log under `%LOCALAPPDATA%\Yardlet\remote`, in the Mac's
  format. The small pictures a device sees in a conversation are made with Windows' own codecs
  (`Platform/Windows/WindowsImagePreviews.swift`), never from a file on another computer's share. Keep this computer awake on power, the Mac's switch, holds a power request for the system while the
  remote is on and the computer runs on mains power or has no battery (`Platform/Windows/WindowsPower.swift`,
  `PowerCreateRequest`, shown in `powercfg /requests`); the display can still turn off. Connect from outside, the Mac's switch too, closes only the room on the relay. While the remote is off it opens nothing, and turning it off closes its listener, its connections and its
  room on the relay. The first time the listener opens, Windows Defender Firewall asks whether Yardlet may take
  connections on private and on public networks; a phone on the same network reaches it only on a network whose
  profile was allowed. A build carries
  its relay as the Mac's does, written from `YARDLET_RELAY_URL` or Packaging/RelayURL (out of git), but in a file
  beside the executable, `YardletRelayURL`, rather than in Info.plist (`Windows/scripts/place-relay.ps1`); a build
  without it has no relay, and the app CI gathers carries `https://relay.yardlet.app`, as a public Mac build does.
- **The Yardlet account and links.** Settings › Yardlet Account, a page of its own above the list in a build that has a
  relay, signs in to the relay's account as the Mac's does (`WinUI/YardletAccountSettings.swift`,
  `RemoteControlService.signIn(with:)`,
  docs/REMOTE_PROTOCOL.md, "12.1 Linking through an account"): Sign in with each provider the relay offers opens the
  browser, Copy link copies its address while the app waits, and the relay's answer comes back to
  `yardlet-remote://auth`. When Windows refuses the computer's own key, the page says so, and opening it again or Pair…
  reads the key again (`RemoteControlService.isKeyUnavailable`). The account's token is kept in Credential Manager (`WindowsRemoteSecret` in
  `Platform/Windows/WindowsRemoteHost.swift`). Signed in, the page lists the account's other computers that are not
  paired here, with Connect, which links through the account (`RemoteHostDirectory.connect(to:service:onCode:)`),
  shows the number to confirm on the other computer, and opens the computer once linked.
  `Platform/Windows/WindowsLinks.swift` registers the `yardlet-remote` scheme for the current user
  (`HKCU\Software\Classes\yardlet-remote`, the executable with the link as its argument) as the app starts: an
  installed app always; a portable copy or a build run from elsewhere only when nothing else is registered, or when the
  registered program is gone from a fixed drive. Windows starts a second
  process for a link; before the Windows App Runtime starts, it finds the running app's message-only window (class
  `YardletLinkWindow`, titled with the data folder), hands it the link with `WM_COPYDATA`, lets it come forward and
  ends. The running app passes a
  sign-in's answer to `RemoteControlService.receiveSignInCallback(_:)` and shows Settings › Remote, and puts a pairing
  link in that group's field without connecting, as the Mac does: the person chooses Connect, so a link a page
  opens never pairs on its own. With no app running, the new process starts as usual and takes the link itself, and
  the task the app would otherwise restore does not replace Settings; a sign-in's answer then has no sign-in waiting
  for it and is ignored.
- **The default browser.** Yardlet can be chosen under Settings › Apps › Default apps in Windows, as on the Mac
  (docs/BROWSER_HOST.md, "Default browser"); it never asks to be. As it starts, an installed copy, not a portable
  one, a build run from elsewhere or a check, registers itself for the current user
  (`Platform/Windows/WindowsBrowserRegistration.swift`):
  `HKCU\Software\Clients\StartMenuInternet\Yardlet` with its capabilities for http, https, .htm, .html, .xht and
  .xhtml, the classes `YardletHTML` and `YardletURL`, and its line in `HKCU\Software\RegisteredApplications`.
  Uninstalling removes them. Windows then starts `NativeHarnessClient.exe --outside-link "%1"`; with that argument first,
  exactly one more is read, so an address cannot add arguments. The link or page goes to the running app as a pairing
  link does, and `AppModel.openExternalLinks` opens it beside the task the front window shows, on the new-task screen,
  or with no room in either in another browser. What Yardlet opens outside itself goes to the default browser
  unless that is Yardlet, then to Edge, or without it to the first other browser registered
  (`Platform/Windows/WindowsOutsideBrowser.swift`), so an address does not come back.
  Links, folders, files and other apps open from a thread of their own (`WindowsShellOpening`): Windows handles the
  window's input while it opens something, and a click handled inside another click ends a WinUI app.
- **Harness CLIs.** The engine finds a harness's runtime by Windows' rules (`Runtime/ExecutableLookup.swift`, "Paths
  and executable lookup" below), so Claude Code's `claude.exe` in `%USERPROFILE%\.local\bin` and npm's shims in
  `%APPDATA%\npm` are found as a person's own terminal would find them. Harnesses, their account commands and
  checks, MCP servers and the Git and `gh` commands Yardlet may stop start with `NativeProcessTree.run(_:)`, which on
  Windows starts what npm's `.cmd` shim would, Node.js on the package's script, and refuses any other batch file
  (`Runtime/NPMCommandShim.swift`, "Foundation `Process`" below), then puts the process in a job object of its own
  (`Platform/Windows/NativeProcessTree.swift`): `terminate(process:)` ends the job, and so the node and MCP servers
  a CLI started, and when Yardlet exits Windows ends whatever is left in its jobs.
- **Application and message loop.** `Windows/Bindings/Sources/WinUIApplication/XamlApplication.swift` is the
  application type the app derives from. Its `main()` starts the Windows App Runtime through the Windows App SDK's
  bootstrapper, creates the application as the type `@main` names, and runs the thread's message loop. Between
  messages the loop waits for the next one, the main dispatch queue's event or Foundation's next timer, so Swift's
  main actor runs on the window's thread and an idle window uses no processor time. The wait returns for any message
  left in the queue (`MWMO_INPUTAVAILABLE`): Foundation's main run loop on Windows dispatches one Windows message in
  each pass and leaves the rest marked as seen, and a wait for new messages alone slept through them (seen as a UI
  Automation request unanswered for a minute). Windows also runs loops of its own on this thread, in which nothing of
  ours would go on: while a window is moved or a button of its title bar is held, and while a dialog of this thread is
  open, as the file chooser of a web page is, which WebView2 shows from here. Each window hears of them
  (`WM_ENTERSIZEMOVE`, `WM_NCLBUTTONDOWN`, `WM_ENABLE` as the dialog disables it) and runs the main queue by a timer
  until they end (`Platform/Windows/WindowsHeldTitleBar.swift`). Once the loop ends, the application lets go of its
  window and updater (`shutDown(exitCode:)`) and `main()` runs the dispatcher queue down, as the Windows App SDK asks of a
  thread that runs its own loop. XAML lets go of the application only as the process ends and XAML's DLL is unloaded, after the
  windowing layer's, and the window the application still held then ended the process in an abort each time the
  window was closed; the install check fails when the app quits with any exit code but 0.
- **A page that comes and goes.** XAML raises `Unloaded` some time after an element left the tree. For one that is taken
  out and put back at once, as a settings page at its second opening, it comes after the `Loaded` of the return. What a
  page ends when it goes, such as following the model, goes through `onLeavingPage` (`WinUI/ConversationCardPlacement.swift`),
  which asks `isLoaded` first; a handler of `unloaded` alone left the page still for good.
- **While nobody can look.** `Platform/Windows/WindowsSight.swift` counts the PC as left while it is locked, its session is
  disconnected or the display of the app's own session is off (`WindowsDisplayNews.swift`, `GUID_SESSION_DISPLAY_STATUS`; a
  dimmed display is on, and so is one Windows says nothing about). Input in the session after the display went off counts it
  as on again. All windows then rest as minimized ones do: conversations, rails, terminals, command output, pets and the
  light over an agent's page aren't drawn, and all are brought up to date when somebody is back. Turns, saving,
  notifications, schedules, mail and what paired devices ask for go on, and a terminal's output is still read. Running
  programs and pull requests are read as seldom as while Yardlet is in the background. Web pages in
  the browser panel and in conversations are hidden for WebView2 (`WebPageRest.swift`), except one that an agent used in the
  last minute, a device watches, plays sound, records, loads, downloads, asks something, fills the screen or has the
  keyboard: hiding it would take the keyboard from it. A window that other windows cover completely goes on, but draws a
  growing conversation, its rail and its terminals only every five seconds (`RedrawPace`), so that its picture in the
  taskbar or a call isn't older than that, and draws what is waiting as soon as it is the front window or can be seen again
  (`WindowCover`, which looks every two seconds while something is drawn or moves, and once a second while covered).
  What comes in such a window, a task's answer or an agent's message, stays unread until the window can be seen.
- **A window that stands still.** `Platform/Windows/WindowsHangWatch.swift` writes a line to `hangs.log` in the folder
  Show Diagnostic Logs opens when the window's thread answered nothing for 2 seconds: the time, the length and
  Yardlet's version, no stack yet. A standstill of 10 seconds is written while it still lasts, since it may end with
  the process. The loop only notes when it starts and stops working. A second thread looks at a turn that lasts longer
  than a second and asks the thread with a window message, which an open menu, a file dialog or a dragged window still
  answers; it sleeps while the window is idle.
- **Screen readers in long views.** WinUI has no element for a panel, so every text and button beneath a scroller, however
  deep, is the scroller's direct child for a program that reads the window, and WinUI gathers that whole list anew for each
  step from one child to the next: reading 1,500 pieces took 8 s, with the window standing still meanwhile.
  `ScreenReader.gather` gives a row, a turn or a block of lines an element of its own that only the raw view knows (a name
  set and taken back makes WinUI create it, `AccessibilityView.raw` keeps it out of what is read). The same pieces then take
  0.3 s and are read as before. A conversation's turns and work lines, lists in an answer, every 40 paragraphs of a long
  answer or a Markdown file, the blocks of a change's lines, the parts of a table in an answer or a file (about 120
  cells each), `KeyedRows` and other rows with several pieces use it. A panel with a name has its element already and is
  left alone; one that is named later must not be gathered, or its name isn't read.
  The rows of a `ListView` can't be grouped: 300 of them in one list take about 6 s.
- **The WinUI bindings.** [swift-winrt](https://github.com/thebrowsercompany/swift-winrt) generates them from the
  metadata (.winmd) in Microsoft's NuGet packages (the Windows App SDK 2.7.0's Foundation, InteractiveExperiences and
  WinUI, the Windows SDK contracts and WebView2), whose versions and SHA-512 hashes `Windows/Bindings/projections.json`
  pins. From 2.0 the Windows App SDK package only names those it is made of, and a restore from a list of packages
  takes each one named and none it depends on, so the list names each. It projects the types that
  file includes and every type their members reach, into `Windows/Bindings/Generated/`, which git ignores; the
  bindings are generated before a build, not kept in the repository. `Windows/Bindings/Package.swift` links them
  into the executable, not into DLLs, and a release build optimizes them for size without reflection metadata.
  swift-winrt's exclusions are not used: it still writes members whose generic arguments name an excluded type.
- **The WebView2 library.** The browser host ([WINDOWS_BROWSER_HOST](design/WINDOWS_BROWSER_HOST.md)) runs on WinUI's
  `WebView2` control, whose classes are in `Microsoft.Web.WebView2.Core.dll`. `place-bootstrapper.ps1` puts it beside the
  executable from the package the bindings come from; the browser itself is the WebView2 Runtime Windows has.
- **The bootstrapper.** The app links the x64 import library for `Microsoft.WindowsAppRuntime.Bootstrap.dll` from
  the Windows App SDK's Foundation package, and `Windows/scripts/place-bootstrapper.ps1` puts the DLL from the same
  package beside the executable, as the Windows App SDK's build targets do. From 2.0 the bootstrapper matches the
  runtime by its major version alone, so the app also asks for at least the version its bindings were generated from
  (2.7.0), and the bootstrapper offers to install the runtime when it finds none that new.
- **The Windows App Runtime.** An unpackaged WinUI app runs on the Windows App Runtime's packages: the framework it
  starts against, and the Main and Singleton packages and the DDLM beside it. The app carries the x64 packages of the
  release its bindings come from, which `place-bootstrapper.ps1` puts in `WindowsAppRuntime` beside the executable
  with each one's identity as its manifest gives it (`MSIX.identities`, written by `generate-bindings.ps1`: Microsoft's
  `MSIX.inventory` names the DDLM and the Singleton by a pattern, not as they install), and puts in place those this
  Windows user lacks
  (`Platform/Windows/WindowsAppRuntimeDeployment.swift`): one counts as there when the user has its family for x64 at
  that version or later (kernel32's `GetPackagesByPackageFamily`), as the Windows App SDK's own deployment counts one,
  and the rest are added with Windows' package manager (`PackageManager.AddPackageAsync`), the framework first and the
  Singleton with its process shut down, as the Windows App SDK adds them. It needs no administrator and shows nothing.
  A PC can have the framework alone, as an app from the Store brings it; there the app started, but registering for
  notifications failed with "Class not registered", since an unpackaged app's registration goes through the
  Singleton's process (`AppNotificationManager::Register` in the Windows App SDK's source). The packages are put in
  place in the installer's hooks ("Installing and updating the Windows app" below) and, for a hook that ran out of
  time or a copy Setup did not install, as the app starts, before the runtime does; with nothing missing that reads
  four package lists and adds nothing. This lets Windows service the shared framework and lets Yardlet use later
  stable 2.x releases without a downgrade. A self-contained build would instead need to ship and service its own
  framework files, resources and activation manifest.

  For a launch check over SSH, start the app in the signed-in user's interactive desktop and close its window there.
  Starting WinUI directly in the SSH service's session 0 can produce a stowed XAML exception (`0xc000027b`) even
  when the same executable opens with the same framework on the desktop.

On Windows, with Swift 6.4.1 and Visual Studio's C++ tools (swift-winrt is C++). MSVC 14.52 (Visual Studio 18.12)
and later accept only clang 22 and later in their C++ headers, and Swift 6.4's clang is 21, so the runners' Swift
(`Windows/scripts/install-swift.ps1`) defines `_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH` for every compile in a
`clang.cfg` beside its clang; a PC with that MSVC needs the same or an earlier MSVC toolset:

```powershell
Windows/scripts/generate-bindings.ps1
swift build --product NativeHarnessClient --force-resolved-versions
Windows/scripts/place-bootstrapper.ps1 -Binaries (swift build --show-bin-path)
```

The app's own module compiles for static linking (`-static`), as its libraries do. Swift's build system leaves an
executable's module out of that, and Swift on Windows would then export the module's public declarations from
`NativeHarnessClient.exe`, and in a debug build, with testability, every internal one, past the 65,535 exports a PE
file can hold.

`windows-engine.yml` builds the Windows app for the same pull requests and branches, beside the
engine, as a check to read, and runs the Windows layer's own tests (`Tests/YardletWindowsTests/`) against it. They
build with `YARDLET_WINDOWS_TESTS=1`, which declares their target and leaves out the release's windowed entry point:
SwiftPM 6.4 hands an executable's linker settings to the test library in every configuration.
`windows-app.yml` runs on `main` and `windows-*` branches whenever anything the Windows app builds changes (the engine
and the Windows layer, the targets beside them, the relay, the package's manifest, the Windows scripts and the
workflow; not the Mac's layers or documents), so each such commit on `main` has an installer to try, and on pull
requests when the Windows app layer, Windows scripts, relay, package manifest or the workflow itself change (a
`windows-*` branch's pull request does not run it a second time). It builds a release, opens it on the
runner, measures it, types Korean into its composer through the Microsoft Korean IME, and checks that Shift+Enter
starts a new line and sends nothing, and that the notification area icon is shown, closing the window hides it,
a click on the icon shows it again and the icon's Quit command ends the app with exit code 0
(`Windows/scripts/check-window.ps1`, with `Windows/scripts/tray.ps1`; the install check quits the same way, and accepts a quit on close only where the icon could not be added: a
process the check starts at medium integrity cannot reach the runner's elevated Explorer). It then starts the relay (`relay/`) and the fixture host on it
(`Windows/scripts/start-remote-host.ps1`) and, in the same step, since a Windows runner ends the programs a step
started when the step ends, pairs the app with the host through Connect to another computer, opens a task, sends a message and
waits for the answer to stream in, captures the host's tasks that wait on an approval or a question, ended on an error
or a plan limit, finished, or still run, answers the approval on the host from its card (the answer that saves a rule
asked about first and cancelled, then Allow), after showing each project's tasks with Show more and opening the host's
menu at the sidebar's foot, starts a task from Home's New task on the host and waits for it to show,
then removes the host with Remove… and its question, which closes its window and
takes it off the list (`Windows/scripts/check-remote.ps1`, through UI Automation). It installs a
stand-in harness the way npm installs one (`Windows/scripts/fake-harness/`, whose `kimi.cmd` npm itself writes into
`%APPDATA%\npm`) and opens the app with `YARDLET_QA_HARNESS_CHECK=kimi-code` (`WinUI/QAHarnessCheck.swift`, a QA
variable like `YARDLET_QA_EVENT_LOG`): the app finds the shim as a new task would and runs the engine's verification
probe on it, which starts it through Node.js for `--version` and the ACP handshake and stops it. The stand-in starts
a detached process of its own, which outlives a stop of the stand-in alone, as the check shows first without the
app; the check passes when that process ended with the app's stop (`Windows/scripts/check-harness.ps1`). With that
stand-in, which serves one ACP turn that asks to edit a file, the app then starts a task from New task with its Send, allows the
request from its card, opens the turn's folded work and the edit's line until its diff shows, waits for the answer to stream in, and opens again to find
the answer kept; a second turn is then stopped with Stop while it waits on its request, which must reach the stand-in
as ACP's `session/cancel`, end the turn and leave the stand-in running (`Windows/scripts/check-local.ps1`); while the stand-in runs, no console window opens beside the ones already there,
which a console program started on its own first shows the count would see. That task is then served to phones
on the engine's client connection (`yardlet-remote-fixture --pair`, `Windows/scripts/check-remote-host.ps1`): the app
neither listens nor holds a room while the remote is off, turns it on in Settings › Remote, pairs and copies the link;
one phone pairs from the link without its relay and so over the runner's own network address, another from a new link
without its direct addresses and so through a local relay, and each lists the tasks and has a message answered,
allowed on the app's card. A .NET WebSocket shows the listener refuses a browser's handshake and closes a text frame
with 1003; the phones are listed among the devices, and turning the remote off closes the listener, a connection
still open and the room. The runner's phone reaches the listener from the same computer, which Windows' firewall
does not filter, so what another device on the network needs is the firewall's permission above. The run then
imports a conversation the stand-in saved before the app saw it: Import conversation, the stand-in, a folder chosen in
Windows' folder dialog through Choose folder…, the conversation the stand-in lists only for a folder written as
Windows writes it, and its turns, which the stand-in replays as it loads, drawn in the main window with the task's row
chosen (`Windows/scripts/check-import.ps1`). It installs the Codex CLI with npm on the runner's profile, where Codex
never ran, and opens the app with `YARDLET_QA_HARNESS_CHECK=codex`: the probe starts Codex's App Server in the
environment a task gives it, Codex's home among it, for `initialize` and one page of `thread/list`, which need no
sign-in, and Codex ends at once unless that home is a folder written as Windows writes it
(`Windows/scripts/check-codex.ps1`). The run
gathers the app with its resource folder, the Swift runtime and the Windows App Runtime's packages it puts in place beside
it, to open on a PC that has no Swift, and uploads it (`windows-app-bin`). It opens what it gathered from another folder with
the build folder out of reach and checks that XAML loads from the latest compatible stable runtime or later. Last, it packs the app, installs it, updates it and removes it (`Windows/scripts/check-install.ps1`, "Installing
and updating the Windows app" below), and uploads the first installer it packed
(`windows-app-ci-test-only`: its feed is a folder on the runner, so a copy installed from it never finds an update).

**Checking a window while someone uses the PC.** With `YARDLET_QA_BACKGROUND=1`, as on the Mac, the app opens its
windows to the left of every screen and does not activate them (`WinUI/QABackground.swift`). Whatever drives the app
must leave the keyboard alone too. UI Automation gives the focus to what it selects or fills in unless
`IUIAutomation2`'s `AutoSetFocus` is off, and the managed client (`System.Windows.Automation`) has no such switch. A
console program started without a console, such as a debug build of the app or PowerShell, opens a terminal window in
front of the others, so start it under `conhost.exe --headless`.
A host and the computer paired with it can both be checked on one PC: in this mode a debug build with
`YARDLET_REMOTE_QA_IDENTITY=<file>` (a stored `RemoteIdentity`) and `YARDLET_REMOTE_QA_PORT=<port>` listens on
127.0.0.1 only, without Bonjour or a relay, and leaves the identity and account in the Credential Manager alone
(`WindowsRemoteCheck`). Nothing outside the PC can reach it, so Windows Firewall has nothing to ask.

**Why the screens are Swift.** Before the app target, the same window (sidebar, conversation, composer) was built in
Swift and in C# with WinUI 3 and opened on a GitHub Actions Windows runner. Both held 28–30 MB of private
memory idle and sent Korean typed through the Microsoft Korean IME as typed. C# with Native AOT shipped 6.6 MB and built
in under a minute; Swift shipped a 50 MB executable with its bindings, plus the Swift runtime (56 MB, 37 MB of it ICU,
which the engine needs in any case), and built in about five minutes. Swift was chosen because its screens share the
engine's module and `@Observable` models; C# screens would need a layer that carries the engine's state and events,
and would ship the Swift runtime all the same.

**The generator's version.** `Windows/Bindings/swift-winrt.json` pins swift-winrt at commit `3b20c713`, six commits
after its latest tag `v0.1.404` (`79ffa65c`); they fix dangling pointers in the include filter the bindings rely on
and leaked ownership in generated bridges. `generate-bindings.ps1` builds swift-winrt from that commit, because its
builds are published to a package feed that needs a sign-in, and stops if the checkout is at any other commit.
swift-winrt is still at v0.1, is maintained in practice by one company, and that company archived its prebuilt WinUI
bindings (`swift-winui`, `swift-windowsappsdk`) in October 2025, so the version stays pinned and moves only on purpose.

A fix the app needs before swift-winrt merges it goes on the pinned commit as a patch in
`Windows/Bindings/swift-winrt-patches/`, which `generate-bindings.ps1` applies in name order, is offered upstream as a
pull request, and comes out once a pinned commit includes it. The patches carry two fixes now. In the first, a projected object passed
where WinRT takes an `Object` goes as itself rather than as a wrapper made for the call, so the callee sees its COM
identity (without it, `IVector<Object>.IndexOf` does not find an item appended through the bindings, such as one in
`NavigationView.MenuItems`). The same patch keeps what that change would otherwise break: the runtime class name of a
Swift subclass of a class without overridable methods, and resolving a weak reference that WinRT holds to a projected
object. The second patch is their tests in swift-winrt's own test app. The third finds a class that has no registration in a
library named after its namespace beside the app, as C++/WinRT and C#/WinRT do; WebView2's classes need it. When the pin or the patches change on a
`windows-*` branch, `swift-winrt-tests.yml` builds swift-winrt and runs its tests twice: with the tests
alone, which must fail and so show what the fixes are for, and with the fixes, which must pass.

**If swift-winrt stops being maintained,** in this order: keep the pinned version, which keeps generating the same
bindings; fork it and keep only the fixes the app needs; as a last resort, write the screens in C# with WinUI 3 and
keep the engine in Swift, which needs a layer that carries the engine's state and events to the C# screens.

**What the Windows app does not have yet:** a signature, unless a release is packed with a certificate ("Installing and
updating the Windows app" below). Connectors: a Windows task gets Yardlet's MCP server
(`yardlet-mcp.exe` beside the app, reached over a named pipe, docs/AGENT_BROWSER_TOOLS.md, "Local connection (IPC)")
with its browser, session, schedule, task suggestion, widget, connector and vault tools, and `read_terminal`, but no code mode tools,
since the Windows app has no JavaScript engine for code mode. Its connectors keep their credentials sealed with
DPAPI and sign in through the default browser (docs/CONNECTORS.md, "8. Storage"), and Settings › Connectors lists,
adds, sets up, turns off, signs in again and removes them (docs/CONNECTORS.md, "7. UI"). The vault keeps passwords
behind Windows Hello (docs/BROWSER_VAULT_DESIGN.md, "4.4 On Windows"). A build that was not packed shows its notifications under
the executable's name. Computer Use, the simulator and Android panel and keeping tasks working with the lid closed are
the Mac's alone.

## Installing and updating the Windows app

`Windows/scripts/pack.ps1` packs the app with [Velopack](https://velopack.io) into a per-user installer,
`YardletApp-win-Setup.exe`, which installs without administrator rights into `%LOCALAPPDATA%\YardletApp` with a Start
menu shortcut and an entry in Settings › Apps; a portable zip; and the update package with the feed an installed app
reads (`releases.win.json`). The pack id is `YardletApp`, not `Yardlet`: Velopack installs into `%LOCALAPPDATA%\<pack
id>`, moves aside a folder it finds there that is not empty and deletes it once the install succeeds, and empties that
folder when the app is removed (its `install.rs` and `uninstall.rs`), and `%LOCALAPPDATA%\Yardlet` is the app's data.

What goes in is the app's executable and Yardlet's MCP server beside it (`yardlet-mcp.exe`), and no other executable,
so a program the build made for a check, such as `yardlet-remote-fixture.exe`, stays out; the libraries and resource folder the build put beside it; the Windows App
SDK's bootstrapper and the Windows App Runtime's x64 packages (about 50 MB, nearly all of it the framework); the Swift
runtime; the relay the build carries (`place-relay.ps1`); the client IDs it signs in to services with (`place-sign-ins.ps1`);
Velopack's C library,
`velopack_libc_win_x64_msvc.dll`, at the version and SHA-256 the script pins; and, when `-UpdateFeed` names one, the
feed in `YardletUpdateFeed`. `Windows/scripts/set-app-icon.ps1` writes Yardlet's icon into the packed copy of the
executable, from which the taskbar button, the shortcut and the Apps entry take theirs, and gives the installer the
same icon. In the same resource update, before signing, it writes `VS_VERSIONINFO`: `FileDescription` and
`ProductName` are `Yardlet`, `FileVersion` and `ProductVersion` keep the full pack version, and their fixed numeric
fields use its version core with a zero fourth component when omitted. The resource and its Unicode string table
use English (US), with a matching `Translation`. This supplies the executable's name to Windows surfaces that read
file descriptions. The same update puts `Windows/app.manifest` in, which asks Windows for its segment heap: a long
running app gives more of its memory back with it. A build that isn't packed has no manifest and runs on the usual heap.
The window draws its own title bar with Yardlet's mark (`WinUI/WindowChrome.swift`).

The package says that it needs Windows 11 (`--runtime win11-x64`), so its installer refuses an older Windows with a message
instead of installing an app nobody tries there. The portable zip asks nothing.

The icon is also packed beside the executable as `Yardlet.ico`, for notification registration. Packed builds pass
the name `Yardlet` and this icon to `AppNotificationManager.Register`: the Windows App SDK's automatic shortcut
lookup can fail, and its process fallback uses the executable's filename, even with a version resource. Each
registration overwrites `DisplayName` in its AppUserModelID entry, including one left by an older install, so the
next unelevated launch refreshes an old name without a migration. Builds without the packed icon use the SDK's
automatic lookup.

In the app (`Platform/Windows/WindowsUpdates.swift`), the library is looked for in the executable's folder alone, with
its dependencies from System32, so a build run from its build folder has none and runs as before. Velopack's start
runs before the Windows App Runtime (`XamlApplication.willStart()`): it answers an installer's hook (installed,
updated, replaced, about to be removed) and ends the process, as Setup.exe and Update.exe wait for it to, after the
install and update hooks have put the Windows App Runtime's packages in place within the time Velopack gives them
(25 of the install hook's 30 seconds, 12 of the update hook's 15), and the uninstall hook has let go of the app's
notifications (45 of its 60 seconds). A hook is answered before anything else; any other start claims the data folder
first, and only the copy that has it lets Velopack put in an update of the same major version downloaded earlier that is not yet in
place and open the app again: for that, Velopack ends every process of the installed app, a copy with working tasks too.
Velopack's start also gives the process the AppUserModelID of the app's shortcut (`velopack.YardletApp`). An installed
app whose package names a feed then does
what Sparkle does on the Mac: it looks for an update when it opens and every four hours, unless Settings › General ›
"Automatically check for updates" is off (`YardletChecksForUpdates`), downloads one in the background,
and, when it is of the same major version, once it quits (Quit Yardlet in its notification area menu, or closing its
window while that icon is off), hands the update to Velopack's updater, which waits for the process to
end and puts the update in place without showing anything or opening the app again. A feed that is a GitHub
repository's address is read from its newest ten releases, for the `releases.win.json` among their files, and a
pre-release among them is skipped. So a release that does not sign Windows again carries the latest Windows release's
`releases.win.json`, `RELEASES`, full `.nupkg`, `YardletApp-win-Setup.exe` and `YardletApp-win-Portable.zip` again:
the feed then always finds the latest Windows version however many Mac releases come between, and the installer links
under `releases/latest/download` keep working. No release is marked as a pre-release; a Windows Preview says so in its
title and notes. From 0.12.0 every release also carries the Linux host built from its own commit
(`yardlet-host-install.sh`, and `yardlet-host-linux-x86_64.tar.gz` and `yardlet-host-linux-aarch64.tar.gz` with their
`.sha256`), so the installer address and `yardlet host update`, which read the latest release, always find it
(docs/LINUX_HOST.md, "Installing"). A downloaded update is offered where the Mac offers its own: a strip above the
account at the foot of the sidebar (`WinUI/SidebarUpdateStrip.swift`), the account menu, the notification area's menu
and Settings › General. With no task working, Yardlet restarts right away for an update within the same major version. Otherwise it asks
(`YardletUpdateOffer`, `WinUI/AppQuit.swift`): Restart When Tasks Finish waits until no task has run for five seconds
(`YardletUpdateWaitPolicy`), no open dialog holds words that aren't saved (`DialogLeaving`), and no sign-in to an account
or a connector is under way that began in the last ten minutes; Install and Restart stops them now. Velopack then opens the new version; it shows its own
progress only when a person asked for the restart just now. An update of the same major version that nobody
asked for still installs the next time Yardlet quits.

An update whose major version differs from the installed one (0.12 to 1.0) is downloaded and then left until the
person chooses it (`Domain/AppUpdateVersion.swift`), and so is one where either version can't be read. Nothing else
puts it in place: not quitting, not Relaunch in Settings, and not the next start, where Velopack would otherwise
install whatever package is newer than the app. Velopack's own install at the start is therefore always off, since it
looks through the packages folder itself and could find another package than the one the app checked. After Velopack's
start the app asks the library once which package waits (`vpkc_update_pending_restart`), and when it is of the same
major version hands over that very package with the start's arguments and ends. A copy the updater itself opened
(`VELOPACK_RESTART`) doesn't, so a package that can't be put in place doesn't open the app again and again. Quitting
decides in the same way (`AppUpdateHandOver`), on the version of the package that waits rather than the one the app
remembers: how Yardlet opens again (`AppUpdateRestart`) says nothing about consent, and only the exact version the
person confirmed is let through. The version and whether it needs the question are fixed together when the person
chooses the update (`AppUpdateOffer`, `AppUpdateDecision`), so a version that arrives in between changes neither, and an offer that asked
nothing confirms nothing. Any other package is left, and a restart then opens the installed version again. The
strip, the account menu, the notification area's menu and Settings › General then say "Update to 1.0" instead of
"Restart to update", and choosing it always asks "Install Yardlet 1.0.0?", with no task working too. A package left
this way is found when Yardlet opens, without the network, so the offer is there at once and nothing is downloaded
again. A package that was handed over and not put in place is not taken up like this, so that the next check can find
a newer one. `Windows/scripts/check-install.ps1` tries both starts with the packed app.

In a debug build in the background test mode, `YARDLET_UPDATE_QA=<version>` stands in for a downloaded
update. Velopack checks a download against the SHA-256 the feed lists; nothing
else vouches for it until the files are signed, where the Mac's updates also carry an EdDSA signature that Sparkle
checks. Settings › General shows the installed version with Check for Updates, which looks at once and downloads
what it finds in the same way, and says when a downloaded update waits for the app to quit or for the person; a build with no feed says
that it does not update itself. While an update is downloaded, also by an automatic check, that line tells its version
and how far it is. Velopack waits for its server without a limit, so a check that hears nothing for two minutes, or a
download that stands still for ten, ends there with the reason and the next check asks anew (`AppUpdatePatience`). A check
that failed, one that found no Windows version in the feed's releases included, is repeated after 15 minutes, up to four
times in a row, so a PC that starts Yardlet before its network is up, or runs only for an hour, still gets its updates. The
time of the first failure since the last answer is kept (`YardletUpdateFailing`, `Platform/Windows/UpdateRecord.swift`): once
it is a week old and a check fails, the line says since when, and why. The library tells a failure as its own error values
(`Network(Http(StatusCode(403)))`), which `AppUpdateOutcome.words` turns into the app's sentences. What is handed to Velopack
on quitting is kept too (`YardletUpdateHandedOver`, with the app's folder, so another copy leaves it alone): when the same
version opens again, the update wasn't put in place, and the line says so with the place of Velopack's log, until another
version is downloaded. What a check answered stays for a minute after it was seen, and goes when the page is
shown again or an automatic check ends after that.

Signing takes a certificate and nothing more. `-SignParameters`, or `YARDLET_WINDOWS_SIGN_PARAMETERS`, hands the
signtool `vpk` carries the arguments for a certificate in the Windows user's store, as a smart card's or a cloud
signing service's own tool puts one there (`/sha1 <thumbprint> /fd sha256 /tr <timestamp URL> /td sha256`);
`-SignTemplate`, or `YARDLET_WINDOWS_SIGN_TEMPLATE`, instead gives it a command that signs one file, with `{{file}}`
for its path. `vpk` signs every executable and library it packs that no one Windows trusts has signed, so Microsoft's
keep their signatures, and then Setup.exe. Without either nothing is signed.

A release is packed where its certificate is. `windows-app.yml`, started by hand on the release's tag (a pushed tag
doesn't start it), gathers the app (`windows-app-bin`: the executable, its libraries and resource folder, the Swift
runtime, the relay it was built with, the Windows App Runtime's packages, and `commit.txt` with the commit it was built
from), and keeps it before the checks that follow. On a Windows computer that holds the certificate, with this
repository checked out at that commit and the .NET SDK for `vpk`, but no Swift, `pack.ps1 -Release -Binaries <that
folder> -OutDirectory <an empty folder> -SignParameters '…'` writes the signed installer, the portable zip, the package
and `releases.win.json`, which go on the release beside the Mac's disk images. `-Release` names the repository as the
feed, and stops when the app was built from another commit than the one checked out, when the version isn't
`Packaging/Info.plist`'s, when the folder isn't empty (an older package in it adds a delta to the feed), or when the app
would lack its relay or a required sign-in.

Both `pack.ps1 -Release` and `release-check.yml` require built-in GitHub and Google sign-ins. `place-sign-ins.ps1`
reads the GitHub client ID from `Packaging/Info.plist`. For Google, put `Packaging/GoogleOAuthClient.json` in the
checkout or set `YARDLET_GOOGLE_CLIENT_ID`. The script includes Microsoft sign-in when `Packaging/MicrosoftOAuthClient.json`
supplies a client ID or `YARDLET_MICROSOFT_CLIENT_ID` is set. Without it, people can connect Microsoft 365 with
[their own app ID](CONNECTORS.md#your-own-microsoft-app).

When the Windows files have to come from a later commit than the tag, the tag stays where the Mac's and Linux's
files were made, and the release's notes name the Windows commit. `scripts/release.sh`, which prepares the Mac's
files, prints this order but does not do this part.

Before a release is published, `release-check.yml` compares its Windows files (`scripts/check-windows-release.py`): the
installer, the zip and the feed are there under the names the links use, the feed names packages that are there with
their size and checksum, the version is the release's and no test version, the installer and the zip hold the feed's
package, and the app inside has its update feed, its relay, both required sign-ins and the commit it was built from
(`commit.txt`, which `pack.ps1 -Release` puts into it). A missing signature is a warning, and so is another commit than the
one the release's tag names. A release that carries the last Windows version again is checked with
`-f windows_version=<that version>`.

Removing the app takes its notifications with it: before Velopack deletes the app, its uninstall hook clears what
the app left in Windows' notification center and lets go of its notifications' registration, the
`HKCU\Software\Classes\AppUserModelId\velopack.YardletApp` entry, the activator's `CLSID` and the notification
platform's record of the app (`Platform/Windows/WindowsNotifications.swift`), its entry for launch at login
(`Platform/Windows/WindowsLaunchAtLogin.swift`; a copy that finds there a program that is gone from a fixed drive, as after
its portable folder was moved, puts itself in its place at its start and leaves the switch as it was), and the `yardlet-remote` link
registration and the registration as a browser when they name the app's folder (`Platform/Windows/WindowsLinks.swift`,
`Platform/Windows/WindowsBrowserRegistration.swift`), since none of it means anything once the
app is gone. A link registration that names a program gone from a fixed drive goes too. The Windows App SDK offers notifications only to a process that is not elevated, so an app only ever run
elevated has none to take, and a removal run elevated leaves them. Removing the app leaves `%LOCALAPPDATA%\Yardlet`, its
keys in Credential Manager and the firewall's permission, as moving the Mac app to the Trash leaves its data, and
Velopack's log of its installs, updates and removal, `%LOCALAPPDATA%\velopack\velopack_YardletApp.log`. The chats'
folders, `Yardlet\<date>\<name>` in the Documents folder, stay as the person's own files, which the harnesses worked
in, as `~/Documents/Yardlet` stays on the Mac. The Windows App Runtime's packages stay too: they are Microsoft's,
shared with every app that uses that release, as the Visual C++ runtime is. The
harnesses' own folders, such as `%USERPROFILE%\.claude`, are theirs and are never touched.

`windows-app.yml` checks all of it on the runner (`Windows/scripts/check-install.ps1`): it packs the build twice, as
two versions that read a feed in a folder on the runner. It first removes the Windows App Runtime's x64 packages for
the runner's user; Windows keeps the framework there, so the runner is a PC that has the framework alone, as the PC
that could not register for notifications was, and adding the framework itself is not checked. The first one's
Setup.exe then installs the app without a window,
Velopack's log must show the app answered the install hook in time, the hook's event log must say it added the
runtime's packages, and each must then be there; the installed app opened must find them in place. The installed
folder must hold no other executable, the
executable must carry an icon, `FileDescription` and `ProductName` must be `Yardlet`, and both version strings must
match the pack version before and after updating. The shortcut, the Apps entry and the version must be there, with
the data folder unchanged. Opened, the app must find nothing newer. With the second version's files in the feed, the app opened again
must download it and, once its window is closed, hand it to the updater, after which the installed version must be the
second; opened once more it must say so and find nothing newer. It packs what the run gathered (`windows-app-bin`), as
a computer that holds the certificate does, and signs the second version with a certificate made for the check and
taken out of the store again: its Setup.exe and the executable the update puts in place must carry that signature,
and the Windows App SDK's bootstrapper must keep Microsoft's. Every process on the runner is elevated, where the
Windows App SDK has no notifications, so the app is then opened at medium integrity, as Explorer opens it for a
person, and must register for them, writing its `AppUserModelId` entry and its activator's `CLSID`; a notification is
posted under its AppUserModelID. Removing it, also at medium integrity, must answer the uninstall hook, which must say
it removed the notifications and the registration, and take the installed app, the shortcut, the Apps entry and both
registry entries, and leave the data folder as it was. Where the runner lets the notification center be read, the
notification posted must be gone too.

## The check that blocks new violations

`Tests/NativeHarnessClientTests/EnginePortabilityTests.swift` scans every engine file.

- It looks for forbidden imports (SwiftUI, AppKit, UIKit, Cocoa, WebKit, SwiftTerm, Darwin, Security,
  UserNotifications, CryptoKit, CoreServices, Carbon, ServiceManagement, IOKit, CoreGraphics, QuartzCore, Combine,
  OSLog and os) and macOS-only API rules: names qualified with `Darwin.`, POSIX process control (signals, `waitpid`,
  `pid_t` and the like), `proc_*` and `sysctl`, PTY functions, `posix_spawn`, `copyfile` and cloning, Keychain, `UN*`
  notification types, AppKit types, FSEvents and kqueue, Foundation APIs missing outside Apple platforms
  (`NSDataDetector` and others) and `x-apple.` URLs. Line comments are skipped.
- The allow list is a set of rule names per file, and it is empty. The ceiling is 0.
- A violation in a file that is not on the allow list, or a new kind of violation in an allowed file, fails.
- Path assumptions and `Process` semantics (below) are string and behavior problems, so they are not in the check.
- The engine-only build is the stronger check: it fails on any engine reference to a screen or macOS-layer name, which
  the scan cannot see. A pull request that changes the engine makes it on Windows (`windows-engine.yml`), as a check to
  read.

## What a Windows layer needs

| Part | macOS today | What Windows needs |
| --- | --- | --- |
| `NativeProcessTree` | Collects descendants with `proc_listchildpids` and ends the tree with `kill` (also on the process group), `waitpid` and `usleep`. Every harness transport, Git, the account commands and the protocol process host start processes with `run(_:)` and end them with `terminate(process:)` | Provided (`Platform/Windows/NativeProcessTree.swift`). Foundation's `Process` creates no job object on Windows, and `terminate()` ends only the root with `TerminateProcess`, so grandchildren such as node and MCP servers would stay behind (confirmed: [swift-corelibs-foundation `Process.swift`](https://github.com/swiftlang/swift-corelibs-foundation/blob/main/Sources/Foundation/Process.swift)). `run(_:)` puts each process in a job object of its own (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) right after it starts, `terminate(process:)` ends it with `TerminateJobObject`, and a job is closed once a completion port reports its last process ended. Foundation's `Process` takes no creation flags, so a process the child starts in the moment before it is in the job stays outside it |
| `AccountLoginController` | A `LocalProcessTerminalViewDelegate` driving a PTY through SwiftTerm, `NSWorkspace.open`, URL detection with `NSDataDetector`. The engine keeps the output parsing (`Account/AccountLoginOutput.swift`: `stripANSI`, device codes, input prompts) | `WindowsSignInSession`, a ConPTY over `NativeTerminalSession`; the class itself stays the portable stand-in. The same file finds URLs with a regular expression there, because `NSDataDetector` does not exist in Foundation outside Apple platforms (confirmed: [swift-corelibs-foundation #4305](https://github.com/swiftlang/swift-corelibs-foundation/issues/4305)) |
| `NativeTerminalSession`, `TaskShellProcess` | SwiftTerm `LocalProcess` and a PTY | `NativeTerminalSession` is provided (`Platform/Windows/WindowsTerminalSession.swift`): a ConPTY (`WindowsPseudoConsole`) with a thread reading its output, one waiting for the shell to end and writes in order on a queue. Closing the console ends the shell and what runs in it, and a shell still there after three seconds is ended. A program counts as running while the shell has a child process attached to a console. While a paired device reads the shell, the next output is taken only after the last was passed on, so the reading thread and then the shell wait. `TaskShellProcess` (`Platform/Windows/WindowsTaskShell.swift`) runs the shell commands typed after `!` in such a console: a PowerShell per task that lasts between commands. The command goes into a file the shell reads as a script block, so quotes, line breaks and Korean text need no typing, and a syntax error is printed like any other. Invisible marks written before the output and by the prompt (`Platform/Terminal/ShellOutputMarks.swift`, as on the Mac) say where the output starts and that it is done; ConPTY can pass the prompt's mark on before the last words, so the end waits for a short quiet. Stop sends Ctrl+C, and ends the shell when the command ignores it. A process inherits from its parent whether Ctrl+C is ignored, and one started by WMI or from Git Bash ignores it, so Yardlet turns that off before it starts a console's program. |
| `ScopedFiles` | No-follow descriptors | Provided (`Platform/Windows/WindowsScopedFiles.swift`, on the engine's `WindowsScopedFolder` in `YardletRemote/WindowsScopedFolder.swift`, which the host's file reads below share). The root is opened as it is, links included, as on the Mac; each name beneath it is opened as itself (`FILE_FLAG_OPEN_REPARSE_POINT`), one at a time below the root's final path (`GetFinalPathNameByHandleW`), and refused when it is a reparse point of any kind: a symbolic link, a junction, or a cloud file's placeholder. Each one opened is checked again by its handle's final path, which must be a direct child of the folder before it, so a folder turned into a junction after it was opened (`FSCTL_SET_REPARSE_POINT`) cannot carry the walk elsewhere. The folders on the way stay open without `FILE_SHARE_DELETE` until the next name is open, so none can be renamed or replaced by a link meanwhile; a file is opened sharing everything, so Claude Code goes on appending to it, or removes it, while it is read. A folder is listed through its own handle (`GetFileInformationByHandleEx`), and a name that is not a plain one (a separator, a drive, a stream, a pattern, `..`, or a name Windows reads as another: `CON`, `NUL.txt`, a trailing dot or space) is refused. A volume's root keeps its final backslash (`\\?\D:\`), and names are joined to it without another |
| `WorkspaceFileReplacement` | No-follow descriptors, `renameat` | Provided (`Platform/Windows/WindowsWorkspaceFileReplacement.swift`). The folders down to the file's are held by `ScopedFiles`' walk, and the file is opened as itself, refused when it is a reparse point, and shared for reading and removing only: a program writing to it makes the save fail, and none can write to it from the digest check until it is replaced. A new file is written beside it with its creation time and its hidden, system and not-indexed attributes (`FileBasicInfo`; Windows marks it for archiving, as any changed file) and its access list (`GetKernelObjectSecurity`, `SetKernelObjectSecurity`; a read-only file is refused, and alternate data streams are not carried over), so that, as on the Mac, only its modification time is the save's. The name is checked to hold the same file, and the new file is renamed over it through its own handle (`SetFileInformationByHandle`, `FileRenameInfoEx` with replace and POSIX semantics). Another program reading the file and sharing its removal goes on reading the old bytes; one reading it without sharing its removal, as a C program such as a compiler does, makes the save fail and leaves the file as it was. Because such a reader is often done in a moment, a save refused that way starts again from the digest check up to four times, over about 0.4 s, before it says that another program has the file open. A volume without POSIX renames (FAT, some network shares) gets a plain replacing rename, for which Yardlet's own handle on the old file closes just before |
| `CanonicalPath` (`Files/CanonicalPath.swift`) | `realpath(3)` | An opened file's final path (`GetFinalPathNameByHandleW`); for now Foundation resolves the links |
| The file chooser's private copy (`BrowserAgentWorkspaceFile.privateCopy`) | `openat` one folder at a time without following links | Provided: `ScopedFiles` opens the file one folder at a time and refuses reparse points |
| Removing an account folder's links (`ClaudeAccountHome.unlinkShared`) | `unlink(2)`, which never follows the link | Provided (`Platform/Windows/WindowsFileLinks.swift`): `DeleteFileW` for a file link and `RemoveDirectoryW` for a folder link, never a recursive removal |
| Claude Code's background task output (`ClaudeTaskOutputReader`) | `claude-<uid>` under the temporary folders | `claude` under the temporary folder, or under `CLAUDE_CODE_TMPDIR` |
| SQLite | The macOS SDK's libsqlite3 | Windows's own `winsqlite3` with the Windows SDK's header (`Sources/CSQLiteWindows`), chosen in `Package.swift` when building on Windows |

Other macOS-specific values that the check does not catch:

- `Domain/HarnessKind.swift`: `symbolName` holds SF Symbols names. The screen layer should pick the icon by harness ID;
  Windows uses the logo assets.
- `Account/HarnessAccountBroker.swift`: the user-facing text names macOS Keychain as the Antigravity CLI credential
  location, which on Windows is Credential Manager. `Domain/HostWords.swift` holds both wordings.

## Paths and executable lookup

| Where | Assumption | Recommended handling |
| --- | --- | --- |
| `Runtime/RuntimeProcessEnvironment.swift` | Splits and joins `PATH` with `:`. Fixed `~/.local/bin`, `~/.bun/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and the system folders; `searchDirectories` adds package managers' folders (`~/.volta/bin`, `~/.cargo/bin`, `~/.deno/bin`, `~/.npm-global/bin`, `~/Library/pnpm`), nvm's `~/.nvm/versions/node/*/bin` and Docker Desktop's `bin` | On Windows (`Runtime/ExecutableLookup.swift`): `Path` split and joined with `;`, each folder once in any case, a variable's name read and replaced in any case and the search path named `Path`, `USERPROFILE` as home. A runtime gets its own folder, `%USERPROFILE%\.local\bin`, `%USERPROFILE%\.bun\bin` and `%APPDATA%\npm` ahead of `Path`; `searchDirectories` looks in those, `%LOCALAPPDATA%\pnpm`, `.cargo\bin`, `.deno\bin` and Scoop's `scoop\shims`, then `Path`. A batch file starts only when it is npm's launcher; any other, such as Volta's, stands behind the copies that can start. Python writes to a pipe in the PC's old code page, where a long dash or an emoji ends the script with an error; `withPythonInUTF8` gives every agent's program `PYTHONIOENCODING=utf-8` unless the person set it or `PYTHONUTF8`. The person's own terminal doesn't get it. A Python that reads another one's output with `text=True` has to name `encoding="utf-8"` then |
| `Runtime/RuntimeSelectionStore.swift`, `Runtime/RuntimeRelocation.swift` | Install candidates are `searchDirectories`, the ChatGPT app's bundled Codex under `/Applications/ChatGPT.app` and the Claude app's `~/Library/Application Support/Claude/claude-code/…`; relative paths are split at `/` | On Windows a candidate without an extension is the program it names with PATHEXT's extensions Windows starts, `.exe` and `.com` before `.cmd` and `.bat` (`ExecutableLookup.program(at:)`, which the adapters' and the task's runtime checks also use), and Antigravity's `agy.exe` counts as `agy`. The Claude app's CLI is looked for under `%APPDATA%\Claude\claude-code`, or the same folder inside the app's package (`OtherAppFolders`), and is left to the app to update; the ChatGPT app's bundled Codex is looked for at its macOS path only: where it is on Windows is not confirmed |
| `Domain/HarnessKind.swift` | `relativeExecutablePaths` are POSIX paths without extensions (`.local/bin/codex`, `.hermes/hermes-agent/venv/bin/hermes` and others) | The extension comes from the lookup above; a Python virtual environment's program is in `Scripts` on Windows (`HarnessCatalog.virtualEnvironmentProgram`) |
| `Diff/GitExecutableLocator.swift` | `/opt/homebrew/bin/git`, `/usr/local/bin/git`, `/opt/local/bin/git`, then `/usr/bin/git` | On Windows (`windowsCandidates`): `git.exe` in the folders of `Path` that are absolute, then where Git for Windows is installed for everyone (`%ProgramFiles%\Git\cmd`, `%ProgramFiles(x86)%\Git\cmd`), for one person (`%LOCALAPPDATA%\Programs\Git\cmd`) or by Scoop (`%USERPROFILE%\scoop\apps\git\current\cmd`), and last the one inside Visual Studio (`%ProgramFiles%\Microsoft Visual Studio\<release>\<edition>\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\Git\cmd`) |
| `Diff/GitDiffService.swift` | `/dev/null` as a Git argument (`hash-object -t tree`, `diff --no-index`) | Git for Windows takes this path for the empty tree (confirmed); for `diff --no-index` it is not confirmed. The `/dev/null` that `UnifiedDiffParser` reads is Git's output format and stays |
| `YardletRemote/PathRules.swift`: `isReadAsAnotherNameOnWindows` | A name is the file or folder its text spells | On Windows a name that ends in a period or a space is read without them, and a device's name (`NUL`, `CON`, `COM1`, also before an extension or a colon) is that device in any folder. The text of a path with such a name does not say where it leads, so the path is in no folder (`relativePath(of:in:)` is nil) |
| `Files/WorkspaceFileReach.swift`: `isHere(_:from:)`, `names(aFileHere:from:)` | A path an answer or a tool names may be looked up | On Windows a mere look at `\\server\share` signs in to that computer as the person. A path on a share, in the `\\?\`, `\\.\` or `\??\` forms or of a `file://server/…` address is therefore neither looked up nor offered to open or show, unless it is in a folder the caller works in (the task's folder; for a tool's folder also a project's). The menu of a link, the rail's outputs, the tasks of a file, suggested tasks, the session tools, uploads and attachments all ask this one rule. A page at such an address asks the person first. On macOS and Linux every path is here |
| `YardletRemote/PathRules.swift`: `isAbsolute`, `isRelative`, `names`, `url(for:in:)` | An absolute path starts with `/`, and `/` separates names | One rule for every engine check. On Windows an absolute path starts with a drive (`C:\`, or `/C:/` as a file URL's path writes it) or names a share (`\\server\share`, also in the `\\?\` forms), `\x` and `C:x` are neither absolute nor relative, and `\` and `/` both separate names. Paths from another computer (a remote host's, a personal agent's execution host's) keep their own checks |
| `Files/WorkspaceFileReach.swift`: `onDrive(_:from:)`, `namedByAgent(_:)` | A path an agent writes is a path of the system | Claude's shell on Windows is Git Bash, whose `pwd` names `C:\Users\x` as `/c/Users/x`. The links and pictures of an answer, the folder and project arguments of the task, project, schedule and `run_agent` tools, `spawn_task`'s `cwd`, `browser_navigate` (also as `file:///c/…`), `browser_file_upload`, a mail's attachments and the files Claude's edit tools name all read `/c/…` as that drive when the drive exists, and `/tmp/…` as the temporary folder of Windows, which is Git Bash's `/tmp`, when something stands there. Any other path that names no drive is refused by the folder arguments with a sentence that asks for the whole path |
| `YardletRemote/PathRules.swift`: `relativePath(of:in:)`, `isInside`, `isStrictlyInside` | Whether a path is in a folder is decided by whole names after `.` and `..` are taken out by their text, never by a string prefix; nothing is looked up, so a check that must not follow links resolves them first. macOS and Linux compare names as Swift compares strings. The rules live in `YardletRemote`, under the engine and the phone app, and the engine reads them as its own (`Files/SharedPathRules.swift`) | On Windows names compare in any case, one character for one, as NTFS compares them, and keep their composition. The Windows rules are pure functions over strings, so the Mac tests run them (`WorkspaceFileTests`). A folder's identity (which project a task is in, a sidebar group, the tasks in one folder) compares `ProjectSidebarPresentation.folderKey`, which is `PathRules.key`: on Windows `C:\Repo`, `c:/repo` and `\\?\C:\Repo` are one folder, and on macOS the key is the path as written, as before. What is shown and passed to a CLI keeps the path's own spelling (`normalizedPath`) |
| `YardletRemote/RemoteTaskFiles.swift` (`RemoteFileReader`) | The host's boundary for another device's file reads, listing and saves (docs/REMOTE_PROTOCOL.md §15.22, §15.27) | These rules, with POSIX names compared byte for byte (`comparingBytes`): Swift's strings read two spellings of a name (`é` composed, or `e` and an accent) as one, and a file system that keeps names as bytes, as Linux's do, holds two folders under them. On Windows they compare as NTFS does. The file access beneath the rules is the Mac's (resolving links, `O_NOFOLLOW_ANY`, no-follow descriptors) and Windows' (`YardletRemote/RemoteWindowsFiles.swift`), so a Mac or Windows host serves files (`taskFiles`), Review (`reviewReading`, `reviewWriting`) and saves; a Linux host does not yet. On Windows a request's path is read by these rules, `\` and `/` alike, matched against the task's folders as written and as `GetFinalPathNameByHandleW` gives them (a short `RUNNER~1` name and the long one both match), and then opened one name at a time beneath the folder's final path by `WindowsScopedFolder`, which refuses a reparse point of any kind (symbolic link, junction, cloud placeholder), a stream (`name:stream`), a pattern and a name Windows reads as another (`CON`, `NUL.txt`, a trailing dot or space). An output or a file the conversation names, outside the folders, has its folder opened as Windows resolves it and the file opened as itself, and an output is also matched by the path it is opened at (a short `RUNNER~1` name or a junction above it gives its final path), which a later read or page check may ask for, as on the Mac; only a drive path is opened that way, never a share's, so a request cannot make the host connect to another computer. A named file under the home folder's hidden entries or `AppData` is withheld, judged by the path of the handle opened. The listing (§15.27) walks the folder through its own handles and leaves out reparse points. A folder that holds the home folder serves no files of its own, as on the Mac |
| `Adapters/ACP/ACPProtocol.swift` (`cwd`), `Domain/ClaudeConversationCatalog.swift` (`projectFolderName`), `Adapters/Codex/CodexProtocol.swift` (`folderPath`) | A folder is written as its file URL's path | On Windows as Windows writes it (`PathRules.nativePath`): a file URL's `path(percentEncoded:)` there is `/C:/Users/me/proj/` and its `path` is `C:/Users/me/proj` (confirmed in swift-foundation's source). An ACP agent finds no sessions under the first, Claude Code names its history folder `C--Users-me-proj`, and the first is no absolute path to Codex, whose `thread/start` and `thread/resume` sent it; on macOS and Linux each Codex request sends the URL's path as before |
| `Runtime/CodexEnvironmentManager.swift` (`CODEX_HOME`, the snapshot's files and `sqlite_home`) | A file URL's `path()` is its path | `path()` escapes it as a URL does on every platform (`Application%20Support`, a non-ASCII name as `%XX`), which names no file, and on Windows a file URL's path starts `/C:/`, which no program there reads as absolute: Codex ended with os error 123 on `CODEX_HOME`. A path handed to a file API, a program or its environment is `URL.nativePath` (`PathRules.nativePath(of:)`): `C:\Users\me` on Windows, the unescaped path elsewhere |
| `Account/HarnessAccountBroker.swift` | Finds the Grok home from `GROK_HOME`, or else in `HOME`, on Windows `USERPROFILE` | Keep |
| `Store/SessionRepository.swift`, `Domain/ProviderSessionTitleResolver.swift` | Pass the `URL.path(percentEncoded: false)` string to SQLite | `withUnsafeFileSystemRepresentation`. Whether `path()` becomes `/C:/…` on Windows is not confirmed |

Foundation also provides `~/.yardlet` and `applicationSupportDirectory` (`%LOCALAPPDATA%`) on Windows.

**Preferences on Windows.** `UserDefaults.yardlet` there is `WindowsPreferences`
(`Platform/Portable/WindowsPreferences.swift`, since the engine's own build on Windows uses it too), the file `preferences.plist` beside the
rest of Yardlet's data in `%LOCALAPPDATA%\Yardlet`, not `UserDefaults.standard`. Foundation 6.4.2 keeps the standard ones
in `<profiles folder>\<account name>\AppData\Local`, and an account's profile folder need not carry its name: on a PC where
it does not, that folder does not exist, every write failed without an error, and each start began with the default
settings (theme, language, window and sidebar sizes, switches). A later Foundation asks Windows for the folder. The
first start with the new file copies what the standard ones hold. Foundation also writes preferences only when asked,
which the app did when it quit; `WindowsPreferences` writes a second after a change, so ending without a quit keeps
them too. When another program holds the file, the write is tried again every five seconds until it succeeds. `synchronize()`
answers false for a path beyond ASCII although the file is written, so a false answer counts as a failure only when the
file's modification date did not change either.
It posts `UserDefaults.didChangeNotification` for each change too, as Apple's does and Foundation's elsewhere does not, so
what follows a preference (the context limit for Claude Code tasks, moving tasks between accounts) follows it at once.
Foundation empties the file and then writes it, so an end in between leaves it empty or cut off, which reads as no
settings at all. After each write, and at the start, a file that reads as a whole is copied to `preferences-copy.plist`
beside it, and a start that finds the file broken takes that copy and keeps the broken one beside it; without the file a start is a first one.
Code Windows runs reads and writes `UserDefaults.yardlet`, never `.standard`.

## Foundation `Process`, `FileHandle` and file permissions on Windows

| Item | Windows behavior | Recommended handling |
| --- | --- | --- |
| `Process.run()` | Quotes the arguments by MSVCRT's rules and passes the command line to `CreateProcessW` with no application name and only `CREATE_UNICODE_ENVIRONMENT` (confirmed in its source). `CreateProcessW` starts a `.cmd` or `.bat` through `cmd.exe`, which reads the arguments by its own rules (the BatBadBut family) | Yardlet never starts a batch file: lookup prefers a real `.exe`, and for npm's shim (cmd-shim's format, `Runtime/NPMCommandShim.swift`) `NativeProcessTree.run(_:)` starts Node.js, the `node.exe` beside the shim or else the first in `Path`, on the script under `node_modules` the shim names, with the same arguments. Any other batch file is refused with an error that says so |
| `isExecutableFile(atPath:)` | swift-foundation decides with `SHGetFileInfoW(SHGFI_EXETYPE)` | Not used on Windows: a program is a file with one of PATHEXT's `.exe`, `.com`, `.cmd` and `.bat` (`ExecutableLookup`). Whether `SHGetFileInfoW` treats a `.cmd` as executable is not confirmed |
| `terminate()` / `interrupt()` | Both are `TerminateProcess` and end only the root (confirmed) | `NativeProcessTree.terminate(process:)` ends the job above. A turn stops through the harness's own cancel, which ends no process: Codex's `turn/interrupt`, Claude Code's `interrupt` control request, ACP's `session/cancel`, Pi's `abort` and MSP's `turn/interrupt`. Only Cursor Agent's print mode, whose turn is the process itself, has no cancel; `Adapters/Headless/StructuredHeadlessAdapter.swift` stops it with `NativeProcessTree.interrupt(process:)`, SIGINT on macOS and Linux and the end of the process's job on Windows. Windows has no SIGINT, and a Control-C or Control-Break event would reach every program in the console the app's children share. Whether Cursor Agent keeps a turn stopped that way in its chat is not confirmed |
| A write to a child's standard input after it stopped reading | No SIGPIPE on Windows: the write fails with an error | `Runtime/ChildInputPipe.swift` (`Pipe.childInput()`, used for every child's standard input) sets `F_SETNOSIGPIPE` on macOS only (`#if canImport(Darwin)`), so a CLI that exits before it reads fails the write instead of ending Yardlet. Linux has no such flag: ignore SIGPIPE in the app and restore it for children. Every writer already handles the error. It also marks Yardlet's end close-on-exec, because a terminal's shell is forked with everything Yardlet has open, and a shell that outlived Yardlet would keep the child's input open. On Windows neither end is inheritable by other children: Yardlet clears the flag on its pipes and sets it on a child's own ends only while that child starts (`ChildStart`) |
| `FileHandle.nullDevice` as a child's standard input, output or error | Swift 6.4's `Process` opens NUL for it without making the handle inheritable, so the child gets a handle that names nothing (seen on a PC: the standard error in `agy acp`'s process parameters was no handle in it, and `agy acp` waited on its first log line and never answered `initialize`). swift-corelibs-foundation's later change that duplicates each handle for the child (#5619) passes NUL inheritable; which toolchain carries it is not confirmed | `FileHandle.childNullDevice()` (`Runtime/ChildInputPipe.swift`) opens `\\.\NUL` itself, which `Process` hands over as it does any other file, for each child Yardlet starts with no input or with an output it drops |
| `FileManager.createFile(atPath:contents:)` and `Data.write(to:options: .atomic)` | Both write `.dat.nosync<process>.<thread>` beside the file and rename it, through a handle every child inherits (confirmed in the source of Swift 6.4.2). A child started at that moment holds the file, so the rename is refused with error 32, the file stays, and `createFile` only answers `false` (about 1 in 1,000 while programs start all the time). `_mktemp_s` then looks for the next free name in the ANSI code page: where the path has other letters, such as a user name in Hangul, it never sees the file that stayed, and every later write of that thread into that folder fails too (measured) | Saved data goes through `StateFile.write` (`KeptFile.replace`), whose handles no child inherits. `TemporaryItem.makeForOutput(_:)` (`Runtime/TemporaryItem.swift`) makes a new file, such as one for a child's output, with `CREATE_NEW` and passes on what Windows says; that file may be deleted while a child still holds it. `Data(contentsOf:)` and `Data.write(to:)` without `.atomic` use handles no child inherits |
| Deleting the temporary folder or file of a child that has just been told to end | Windows refuses: the folder a program runs in and a file it has open stay until it has ended (an empty folder for each look at a Claude account's limits was left that way) | `TemporaryItem.remove(_:)` (`Runtime/TemporaryItem.swift`) tries again for up to 40 seconds. What a run that ended abruptly left is deleted a minute after the start and once a day, when nobody touched it for three days (`Platform/Windows/WindowsLeftTemporaryItems.swift`) |
| `FileHandle(forReadingFrom:)` and `(forWritingTo:)` with a path of 260 letters or more | "The file doesn't exist", while `Data(contentsOf:)`, `write`, `moveItem`, `removeItem` and the file tree's own reader take such a path (tried, with `LongPathsEnabled` off) | `FileHandle.reading(_:)` (`YardletRemote/RemotePrivateFile.swift`) for files of a person, an agent or a CLI. Plain Windows calls take the path through `WindowsFileOpening.extended`. An agent's Git gets `core.longpaths` from `RuntimeProcessEnvironment.withOwnDefaults`, because a worktree's folder is longer than the project's. It stands in `GIT_CONFIG_PARAMETERS`: an agent that keeps variables with "KEY" in their name from its commands would take `GIT_CONFIG_KEY_0` and leave `GIT_CONFIG_COUNT`, and Git then ends with an error. A program can't start in a folder of more than 258 letters; `WindowsProgramStart` says so |
| `FileManager.attributesOfItem(atPath:)` for a file another program holds without sharing | It throws like for a missing file, while `GetFileAttributesExW` answers (tried) | Code that deletes or records what is gone asks `WindowsRewindFiles.kind(at:)` or `FileLinks.identity(at:)`, which say "missing" only for errors 2 and 3 |
| `readabilityHandler` | Supported through `DuplicateHandle`, `_open_osfhandle` and a Dispatch read source (confirmed: [`FileHandle.swift`](https://github.com/swiftlang/swift-corelibs-foundation/blob/main/Sources/Foundation/FileHandle.swift)) | No change needed |
| `process.environment` | Windows environment variable names are case-insensitive. Foundation adds the app's own `Path` to a child's environment that has none under exactly that name (confirmed in its source) | `NativeProcessTree.run(_:)` names each variable once, the search path as `Path` (`ExecutableLookup.normalized`) |
| `.posixPermissions` 0o600 and 0o700 (private files such as provider connections, drafts and the vault: `ProviderConnections`, `ComposerDraftRepository`, `VaultCenter` and others) | There are no POSIX modes, so access by the user alone is not guaranteed | Store under the user profile with an ACL. How Foundation applies this attribute on Windows is not confirmed |

## External dependencies

| Dependency | Engine use | Windows | Evidence | Recommended handling |
| --- | --- | --- | --- | --- |
| swift-markdown 0.8.0 (swift-cmark 0.8.0) | `Transcript/TranscriptInlineContent`, `Transcript/TranscriptMarkdownDocument`, `Diff/MarkdownReviewDiff`, `Domain/TaskAttention` | The manifest has Windows-specific settings. Builds on Linux and with the Windows app (confirmed) | `CMARK_GFM_STATIC_DEFINE` `.when(platforms: [.windows])` in swift-markdown's `Package.swift`, `#if os(Windows)` in swift-cmark's `Package.swift` | Keep it in the engine |
| swift-crypto 5.0.3 (in place of CryptoKit) | `CodexEnvironmentManager`, `ClaudeSubagentTranscriptReader`, `YardletRemote` | Builds with the Windows app (confirmed) and in its own CI; its README names ARM64 Windows | Builds on Linux (confirmed) | Keep |
| SwiftTerm 1.18.0 | None; the macOS layer and screens only | Only the terminal parser builds. No PTY or view (confirmed) | The manifest's `os(Windows)` branch leaves out the `Apple`, `Mac` and `iOS` sources, and `LocalProcess.swift`, `Pty.swift` and `HeadlessTerminal.swift` are under `#if !os(iOS) && !os(Windows)` | The Windows app builds the parser and gives it ConPTY's output; the view is its own (`WinUI/TerminalGridView.swift`) |
| Sparkle 2.10.1 | None; only the macOS layer imports it (`Platform/macOS/YardletSparkle.swift`), and it is linked only on macOS (`.when(platforms: [.macOS])`) | Not used | `Package.swift` | Windows updates through Velopack |
| Velopack 1.2.161 (`vpk` and its C library `velopack_libc`) | None; the Windows layer loads the library at run time (`Platform/Windows/WindowsUpdates.swift`) and links nothing of it | Packs, installs and updates the Windows app ("Installing and updating the Windows app" above) | `Windows/scripts/pack.ps1` pins the version and the library's SHA-256; `windows-app.yml` installs, updates and removes the app | Keep the packer and the library at one version |
| CSQLite (`systemLibrary`, `link "sqlite3"`; on Windows a C target linking `winsqlite3`) | `Store/SessionRepository`, `Domain/ProviderSessionTitleResolver` | Windows ships SQLite as `winsqlite3.dll` with the header in the Windows SDK. Builds on Linux with the system's libsqlite3 (confirmed) | `Package.swift`, `Sources/CSQLite/module.modulemap`, `Sources/CSQLiteWindows` | Keep the system's SQLite on each platform |
| Observation | Many `@Observable` models | A Swift toolchain module, imported explicitly outside Apple's platforms. Builds on Linux (confirmed) | The Linux build | Keep as is |
