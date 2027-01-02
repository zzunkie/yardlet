# Architecture

A map of the code and the documents: which target owns what, where a kind of change starts, and which
document and tests to read first. The rules for contributing are in [CONTRIBUTING.md](../CONTRIBUTING.md);
the rules for coding agents are in [AGENTS.md](../AGENTS.md). Each document below owns the details of its
area; this page only points to them.

For what Yardlet does, by product area, start with [FEATURES](FEATURES.md): a one-page tree that links each
capability to the section that owns it.

## Targets and layers

All Swift targets are declared in [Package.swift](../Package.swift). Which of them a build includes depends on
the platform and on three environment variables: `YARDLET_ENGINE_ONLY=1` and `YARDLET_CEF_DIR` for the product
targets, and `YARDLET_WINDOWS_TESTS=1` for the Windows tests.

| Target or folder | What it is | Boundary |
| --- | --- | --- |
| `NativeHarnessClient` (`Sources/NativeHarnessClient/`) | The app: its model (`AppModel*.swift`), the harness adapters (`Adapters/`), runtime and process handling (`Runtime/`), domain types (`Domain/`), projections the screens read (`Presentation/`), storage (`Store/`), connectors, the vault, the remote bridge, and the screen and platform layers | On macOS an executable, on Windows the Windows app, on Linux the headless host `yardlet` |
| Engine | Every folder of `NativeHarnessClient` outside the screen and platform layers, plus `YardletAgentTools` outside its `Platform/` | Cross-platform Foundation Swift: no SwiftUI, AppKit, WebKit, SwiftTerm, Darwin, Security, CryptoKit or other macOS-only imports and APIs. `EnginePortabilityTests` scans for them and `YARDLET_ENGINE_ONLY=1` builds the engine alone ([PLATFORM_PORTABILITY](PLATFORM_PORTABILITY.md)) |
| macOS layers | `Views/`, `Browser/` (the WebKit preview), `Development/` (visual fixtures and QA), `Platform/macOS/` and `NativeHarnessClientApp.swift` (`macOSLayers` in `Package.swift`) | Mac only; `Platform/POSIX/` is shared by the Mac app and the Linux host |
| Windows layers | `WinUI/` (WinUI 3 screens) and `Platform/Windows/`, on the bindings in [Windows/](../Windows/README.md) | Built only on Windows |
| Linux layer | `Platform/Linux/` | The headless host ([LINUX_HOST](LINUX_HOST.md)) |
| `Platform/Portable/` | Foundation versions of what each platform layer provides under the same names | Used by the engine-only build and for what the Windows and Linux layers do not provide yet |
| `YardletAgentTools` | The MCP protocol, the tool catalogs and schemas, and the local connection shared by the app and `yardlet-mcp` | Engine code (Foundation only) outside `Platform/` |
| `YardletMCP` | The `yardlet-mcp` executable that harnesses start as an MCP server | Thin wrapper over `YardletAgentTools` |
| `YardletRemote` | The remote protocol, pairing, the Noise channel and the server, with no UI; the WebSocket listeners per platform | Shared with the iPhone app ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md)) |
| `YardletRemoteFixture`, `YardletRemoteFixtureSupport` | A fixture host behind the remote protocol for the phone client and the remote tests | Not linked by the app |
| `YardletBrowserHost`, `YardletCEFBridge`, `YardletCEFHelper` | The Chromium (CEF) browser host process and its helper | Built only when `YARDLET_CEF_DIR` names a CEF distribution (`scripts/build-app.sh` sets it); Yardlet itself never loads CEF ([BROWSER_HOST](BROWSER_HOST.md)) |
| `YardletSurfacePort`, `YardletCEFAccessibility` | IOSurface hand-off between the browser host and the app; CEF accessibility output in the host contract's shape | Mac only; `YardletCEFAccessibility` is Foundation only so tests run without CEF |
| `YardletSimulatorHost`, `YardletSimulatorHostProtocol` | The helper that shows and drives iOS simulators, and the typed protocol Yardlet speaks to it | Mac only ([SIMULATOR](SIMULATOR.md)) |
| `YardletAgentHost` | Yardlet Agents, the helper that starts agents so macOS asks for their privacy permissions as Yardlet Agents rather than as Yardlet (`Platform/macOS/AgentLaunch.swift` decides how) | Mac only ([README › Permissions](../README.md#permissions)) |
| `YardletComputerUse` | Yardlet Computer Use, the helper that reads other apps' windows for agents and holds the macOS permissions that needs | Mac only ([COMPUTER_USE](COMPUTER_USE.md)) |
| `YardletLidSleep`, `YardletLidHelper` | The lid helper's state, its XPC interface and the privileged helper | Mac only ([SLEEP_PREVENTION](SLEEP_PREVENTION.md)) |
| `CSQLite` | SQLite: the system library on macOS and Linux, `winsqlite3` on Windows (`Sources/CSQLiteWindows`) | |
| `Apps/iOS/` | The iPhone remote, a SwiftUI app built with Xcode on `YardletRemote` | [Apps/iOS/README.md](../Apps/iOS/README.md) |
| `relay/` | The relay that connects devices when the direct path fails, and the push and account endpoints: a Cloudflare Worker in TypeScript | [relay/README.md](../relay/README.md), REMOTE_PROTOCOL §14 |
| `scripts/` | Build, bundle, signing, release, test, localization and QA scripts | See [Checks](#checks) |

Test targets: `Tests/NativeHarnessClientTests/` builds against the Mac app and holds almost every test;
`Tests/YardletHostTests/` builds against the Linux host and `Tests/YardletWindowsTests/` against the Windows app
(`YARDLET_WINDOWS_TESTS=1`).

### Harness adapters

Each harness is described by a `HarnessDescriptor` in `HarnessCatalog.builtIns`
(`Sources/NativeHarnessClient/Domain/HarnessKind.swift`): its executable, launch arguments, install paths and
transport. `HarnessRegistry` (`Runtime/HarnessRegistry.swift`) chooses the adapter for the transport:

| Transport | Adapter folder | Harnesses |
| --- | --- | --- |
| `codexAppServer` | `Adapters/Codex/` | Codex |
| `claudeStreamJSON` | `Adapters/Claude/` | Claude Code |
| `acp` (Agent Client Protocol) | `Adapters/ACP/` | OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes Agent, Kiro CLI |
| `cursorStreamJSON` | `Adapters/Headless/` | Cursor Agent (legacy since the Cursor CLI became Grok Build; [NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#runtime-paths)) |
| `msp` | `Adapters/Muse/` | Muse Code |
| `piRPC` | `Adapters/PiRPC/` | Pi |

A descriptor's `role` says whether the harness starts new coding tasks. Hermes Agent is a resident personal agent
first, so its role is `personalAgent`: it is left out of the new-task choices (`RuntimeSelectionStore.newTaskDescriptors`)
while its saved tasks, accounts and settings work as before ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#runtime-paths)).

The adapters speak to the app through the Yardlet Harness Protocol ([YARDLET_HARNESS_PROTOCOL_V1](YARDLET_HARNESS_PROTOCOL_V1.md)).
Each harness keeps its own sign-in and history; [NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md) says what
Yardlet reads and stores beside it.

## Where to start

### UI or design change

- Read [DESIGN_SYSTEM](DESIGN_SYSTEM.md) first; shared tokens are in `Views/ParityDesignSystem.swift`.
- Screens are in `Views/` (macOS) and `WinUI/` (Windows). What a screen shows is usually computed in
  `Presentation/` or `Domain/` as a projection; change the projection there, not only the view, so the Windows
  app and the remote get the same result.
- User-visible strings go in `Sources/NativeHarnessClient/Resources/en.lproj/Localizable.strings` only.
- A preference a view reads with `@AppStorage` has a key without dots: SwiftUI reads a dot as a key path and would
  evaluate the view again on every write to the store. At launch `PreferenceKeyCarryOver` moves a value saved under an
  earlier, dotted key to its key now, unless that key already holds one, and removes the earlier key and the keys of
  settings that are gone. A renamed key goes in `earlierKeys`, a removed setting's key in `retiredKeys`.
- Render the view in light and dark with `WindowlessRender` (see `Tests/NativeHarnessClientTests/WindowlessRenderTests.swift`;
  images go to `.build/windowless-render-qa`) or check it in the running app, and attach both screenshots.

### New ACP harness

- Add a `HarnessKind` and a `HarnessDescriptor` with `transport: .acp` in `Domain/HarnessKind.swift`. The shared
  ACP adapter (`Adapters/ACP/ACPAdapter.swift`) then runs it; avoid harness-specific branches unless the harness
  really differs from ACP.
- Add its logo to `Resources/HarnessLogos/` (with its source in `SOURCES.md`) and its case in
  `Domain/HarnessLogoAsset.swift`.
- If it has a home folder or environment variable for separate accounts, follow
  `Account/ProviderConnections.swift` and [PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md).
- Tests to extend: `HarnessCatalogTests`, `ACPAdapterTests`, `ACPProtocolTests`, `ACPSessionHistoryTests`.

### Existing harness adapter or session storage

- Read [NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md) before touching storage, import, resume, titles or
  the Account Center, and [ACCOUNT_SELECTION_UX](ACCOUNT_SELECTION_UX.md) for account choice.
- The adapter is in `Adapters/<Harness>/`; process launch and environment are in `Runtime/`; Yardlet's own
  index is in `Store/`.
- Keep a session ID with the storage it was saved in, and never rewrite provider-owned history.
- A child process pipe stays readable after its writer closes. `FileHandle.readChunks` removes its
  readability handler before delivering the end callback so an exited child cannot keep a CPU busy.
- Codex can deliver a terminal event before the reply to `turn/start`. Retry and resume keep that
  terminal state when the reply arrives. Turn-scoped cleanup must be registered before sending the request.
- Tests to extend: the adapter's and protocol's own tests (`CodexAdapterTests`, `CodexProtocolTests`,
  `ClaudeAdapterTests`, `ClaudeProtocolTests`, `ACPAdapterTests` and the like), with the shared transcripts in
  `Tests/NativeHarnessClientTests/Support/ConversationFixtures.swift` and `TranscriptProjectionFixtures.swift`.

### Personal agent provider

- Read [PERSONAL_AGENTS](PERSONAL_AGENTS.md#providers) first.
- A provider is a `PersonalAgentClient` registered as a `PersonalAgentProvider` with its own
  `PersonalAgentProviderID`; `PersonalAgentRouter` (`Domain/PersonalAgentRouter.swift`) lists every provider's
  agents and sends each call to the provider named in the agent's identity. Dots (`Adapters/Dots/`) and Hermes
  Agent (`Adapters/Hermes/`) are registered in `AppModel.personalAgentProviders`; Hermes only when the selected
  Hermes CLI offers `hermes gateway attach`.
- Say what the provider supports with `PersonalAgentProviderCapabilities` on each agent; screens and the router
  read those flags rather than the provider's name. Memory files (`memoryFiles`, `saveMemoryFile`) and stopping a
  turn (`cancelTurn`) are provider-neutral methods behind the `memoryFiles` and `stopTurn` flags, so another
  provider reuses the details panel's **Memory** card and the composer's Stop button by implementing them.
- Tests to extend: `PersonalAgentTests` (a second fixture provider beside Dots), `DotsServiceTests`,
  `HermesPersonalAgentTests` (a fake `hermes-gateway-v1` socket in `Support/FakeHermesGateway.swift`).

### MCP tool or connector

- Read [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) (tools, injection per harness, code locations, security)
  and [CONNECTORS](CONNECTORS.md). Agents outside Yardlet reach a fixed five-tool subset through
  [EXTERNAL_AGENT_BRIDGE](EXTERNAL_AGENT_BRIDGE.md), whose allowlist does not grow with the task tools.
- Tool definitions are catalogs in `Sources/YardletAgentTools/`; their answers are in
  `Sources/NativeHarnessClient/AgentTools/` and `AppModel+*Tool*.swift`; connectors are in
  `Sources/NativeHarnessClient/Connectors/`.
- Every tool schema costs prompt budget in every harness: extend an existing tool before adding one, and keep
  descriptions short without dropping safety rules.
- Tests to extend: `YardletMCPServerTests`, `AgentToolInjectionTests`, `BrowserAgentToolsTests`.

### Remote protocol, iPhone or Windows

- Read [REMOTE_PROTOCOL](REMOTE_PROTOCOL.md); it is the contract both sides implement. The design record is
  [design/REMOTE_V2_DESIGN](design/REMOTE_V2_DESIGN.md).
- The protocol and server are in `Sources/YardletRemote/`; the app's side is in
  `Sources/NativeHarnessClient/Remote/` (`AppModelRemoteBridge*.swift`); the phone client is in `Apps/iOS/`;
  the relay is in `relay/`.
- Change the protocol document in the same pull request, and keep older clients working or say why not.
- For Windows, read [PLATFORM_PORTABILITY](PLATFORM_PORTABILITY.md), "The Windows app", and
  [Windows/README.md](../Windows/README.md), which has the build and test commands.
- Remote account and Mac agent-tool observers receive preference changes on the posting thread and
  schedule model updates on the main actor. Synchronously waiting for the main thread here can deadlock
  a background preference writer against a main-thread flush.
- Tests to extend: `RemoteProtocolTests`, `RemoteServerTests`, and `relay/test/` for the relay.

### Performance or main-thread work

- Read [PERFORMANCE_BENCH](PERFORMANCE_BENCH.md); the bench is in `scripts/perf-bench/`.
- Work done on the main thread for every provider event, publication or timer tick must scale with what changed,
  not with the whole history. `AppModelPublicationCounts.swift` counts publications; check a change with a long
  history and count publications and redraws, not only the result.
- `TranscriptEntryList` keeps the positions of what is still open in a conversation (pending permissions, running
  activities, running compactions) and of each activity by ID through every edit, so ending a turn or a runtime and
  updating an activity touch only those entries. Taking a runtime off a task (`AppModel.detachRuntime`) publishes and
  saves the conversation only when that settled something or a change was still unpublished, and a Codex thread only
  when its state changed or its read cache is not from the state shown. The check for background work, which the memory
  saver makes for every attached task, reads the running activities `TranscriptTurnsCache` keeps from the last
  publication.
- TextKit lays out a paragraph whole, however little of it is in view. The Files pane's text reader therefore folds a
  line longer than `FoldedLines.rowUnits` UTF-16 units into rows, each a paragraph of its own
  (`FoldedLineContentStorage`), and lays out and colors only the rows in view. The file's text, selection, copy and find
  are unchanged, a row never starts inside a composed character, and the line's number is on its first row. The storage
  returns the same paragraph for a row until an edit reaches it, since a new one makes TextKit lay the row out again
  and TextKit holds paragraphs only weakly. Rows moved by an edit above them have their layout invalidated; without
  that, scrolling to them can show nothing.
  The read-only window for large files counts rows from `WorkspaceFileDocument.paragraphStarts`, which follows TextKit's
  paragraph breaks (a lone carriage return and U+2029 as well as a line feed) and is found as the file is read, off the
  main thread. The text view reaches its content storage through its layout manager and never holds it: on macOS 27
  AppKit can keep a closed text view, and the file's text would stay with it. Closing the reader also clears the text
  its window reads from.
- Tests to extend: `StreamingPublicationTests`, `WorkspaceFileReaderTests` and the in-process benchmarks the bench
  document lists.

## Checks

| Check | Command |
| --- | --- |
| Build | `swift build --build-system native` |
| No warnings in product targets | `swift build --build-system native 2>&1 \| tee build.log; scripts/product-warnings.sh build.log` |
| Tests for the contract you changed | `swift test --build-system native --filter <TestClass>` |
| Quick suite, as CI runs it | `./scripts/test-fast.sh` |
| Engine without screens | `YARDLET_ENGINE_ONLY=1 swift build --build-system native --target NativeHarnessClient --force-resolved-versions` |
| Light and dark renders | `swift test --build-system native --filter WindowlessRenderTests` (renders are left out of `test-fast.sh`) |
| Localization catalogs | `python3 -B scripts/l10n.py check` (`--strict` for full parity) |
| Relay | `cd relay && npm ci && npm run typecheck && npm test` |

### Checks that only tighten

Some rules are kept by tests that read the source, so a change that breaks one fails the quick suite:

| Test | Rule |
| --- | --- |
| `SourceCommentLintTests` | Swift, C, Objective-C and header files in `Sources/`, `Apps/` and `Tests/` contain only tool directives and license headers in comments. |
| `EnginePortabilityTests` | Engine code uses no macOS-only frameworks or APIs. |
| `HarnessBranchLintTests` | The Mac views, the Windows app and the remote bridge compare no harnesses; what differs is decided in a projection (a file named `…Projection.swift`). The bot engine (`Bots/`) also names no harness, `HarnessKind` or harness ID: it reads agents as opaque IDs. |
| `AppModelStateLintTests` | `AppModel` gains no stored properties and no dictionaries keyed by an ID; a feature's state gets an owner of its own. |
| `TaskRuntimeLintTests` | Only `AppModel+TaskRuntime.swift` decides which CLI a task runs. |
| `ViewSourceLintTests` | Every prominent button takes the accent; only `DesignGlass.swift` draws glass, since it also holds the solid surface for macOS 15 and Reduce Transparency; no view makes the agent tool service while it is made or in a modifier, before the launch read of its settings ends; the browser panel's views reach the vault only through `preparedVault`; a Windows event handler in `WinUI/` holds no control but `self` weakly, since swift-winui releases the Swift wrapper of a control once the window holds it, and takes the control from the event's sender instead; no view sizes its content with a panel's width constant less an inset (`.frame(width: SessionRailPlacement.width - …)`), which runs under a legacy scroller: content takes the width its scroll view gives it; and the Settings and diff views write no `ParitySpace` or `ParityRadius` value as a number. |
| `SignalHandlerLintTests` | No `main.swift` passes a closure to `signal()`: top-level code runs on the main actor, and such a closure traps when the signal arrives on another thread. |
| `WholeNumberLintTests` | A number that comes from JSON (an answer, a tool, a page, another computer, a message to the browser helper) becomes a whole one with `exactly:` or `saturating:` (`WholeNumbers.swift`; the helper has its own in `HostIO.swift`), since a plain `Int(…)` of a number that doesn't fit ends the app; and no check compares with `Double(Int64.max)` or `Double(UInt64.max)`, which are one too many. |
| `SystemNoticeLintTests` | Words Yardlet sends a task on the person's behalf come from `YardletSystemNotice`, and no source passes literal words to `HarnessUserInput(text:)` except a slash command. |
| `SurfaceParityLintTests` | Another computer's window draws the platform's own screens through an adapter, and the engine's desktop projections reach both the Mac's views and the Windows app (see "Desktop cross-surface parity"). |

Where a rule has existing exceptions, the test lists them with a count or a limit that may only fall. A change
that removes some lowers the number in the same change; a change that must add some raises it and says why in
its pull request.

### Views that measure or publish

SwiftUI runs one `onChange` at most twice in a frame and drops later changes, logs a geometry action that goes back
and forth between two values, and publishes a focused value again whenever it is not equal to the last. In the Mac
views:

- A frame that only places something else (a drop target, a card) is not view state. The geometry action hands it over
  itself, as `WindowStripFrames` does for the tab strips, so the last frame of an update is the one kept. A value that
  AppKit code reads goes through a representable's update, as in `SidebarNestingFeed`. That update changes nothing a
  view observes: drops and menus read one current list from `SidebarNesting`, and only the notice that it changed waits
  until the update is over. The run loop delivers that notice, not the main queue, which stands still while a job on it
  runs a loop of its own; a menu opened before would show its old items until then.
- A row of a lazy list measures its place only while something needs it. While the list scrolls to a row added in the
  same update, it lays its neighbors out in two places in turn; `SidebarPointedRow` measures only the row under the
  pointer.
- What a window publishes to the menus is `Equatable`: `WindowCommand` and the command sets compare the window they act
  on, what the menus show and which commands are offered, not their closures. A command therefore reads the current
  state when it runs, not values captured while the view was drawn, and one that is not always there is an
  `OfferedCommandAction`.

`SwiftUIUpdateFaultTests` checks these and reads SwiftUI's own log for the warnings.

CI workflows are in `.github/workflows/`: `ci.yml` (build, warnings, quick suite), `linux-engine.yml` (engine-only build),
`windows-engine.yml` (engine-only build, the Windows app build and `YardletWindowsTests`), `linux-host.yml`, `windows-app.yml`, `ios.yml`, `relay.yml` and the
nightly `full-tests.yml`.

### Desktop cross-surface parity

A desktop surface is drawn in four windows: this computer's tasks and another computer's, on the Mac and in the
Windows app. Each surface has one engine adapter and one thin renderer per platform: the engine decides what it shows
(a projection, and `TaskSource` or `RemoteHostModel` for whose tasks they are), and `Views/` and `WinUI/` only draw it.
What a window may do comes from `DesktopHostCapabilities` (`Presentation/Surfaces/`): `.local` for this computer, and
`.remote(...)` for another, which offers only what its snapshot answer advertises and never this computer's own
folders, sign-ins or accounts. A screen asks the capability, not which kind of window it is in.

`DesktopSurfaceRegistry` records where each surface stands on each window: one shared screen (`unified`), the same
screen fed by an adapter or shown where the host offers it, a remote screen of its own (`parallelLegacy`, with its
files), or not drawn in the Windows app yet. No new parallel `Remote*` screen is added: a remote window draws the local
screen from the host's facts. `SurfaceParityLintTests` lists the existing parallel remote screens and the projections
the Windows app does not read yet; both lists and the ceiling only fall, and a change that folds a remote screen into
the local one removes it from the list, the registry and the ceiling together.

### Several computers in one sidebar

`MultiHostSidebarProjection` (`Presentation/Surfaces/`) is the engine model for a desktop sidebar that lists this
computer's tasks and those of each paired computer. A task is named across computers by `DesktopTaskKey`: a
`DesktopHostID` (`.local`, or `.remote` with the paired host's ID) and the session ID. With no paired computer the
layout holds only this computer's section and turns off the host sections and the "connect another computer" row, so
the single-machine sidebar stays as it is. With one or more, this computer comes first, then each paired computer in
the directory's order. Each section has its own disclosure key, a connection state (connected, reconnecting,
offline), unread and attention counts from connected hosts only (counted as the attention states count them, so a
child task its parent has already shown is not unread), and its own `SidebarProjection.Layout`. New task and
Host Settings are offered only when the host is connected and its `DesktopHostCapabilities` allow them; an offline
section starts collapsed. The layout also gives Pinned rows (pinned subtasks nested under a pinned parent included)
and search rows with a host badge for remote tasks, and the
hosts a new task can start on, with the reason a host is unavailable.

A paired computer that is not connected still shows its last list. `RemoteSidebarCache` reads the `list.json` that
`RemoteHostCache` already keeps in each host's cache folder (projects, tasks and the time the list last changed), drops
live state such as pending requests, answer lines and running marks, and keeps at most the 1,000 most recent tasks.
`RemoteHostDirectory` loads these lists at startup, refreshes a host's list from memory when its window closes, and
deletes the folder when the host is forgotten. A host that was connected and drops shows the same trimmed list made
from what it last sent, dated by when that list last changed, never its live state. Nothing here changes the remote protocol: the cache holds sidebar
metadata only, never conversations or keys.

`RemoteHostDirectory` also runs automatic connections. `startAutoConnect()` opens every paired host whose
`autoConnect` is on (the default; `setAutoConnect(_:for:)` stores it with the paired host). A host that cannot be
reached is retried after 5, 15, 30, 60 and 180 seconds, then every 5 minutes (`RemoteHostConnection.Timing.desktop`);
a refused snapshot on an open connection is asked again on the shorter 1 to 30 second schedule.
`pauseAutoConnect()` stops retries and connection attempts found through Bonjour while the computer sleeps or the app
is in the background, and `wakeAutoConnect()` checks each automatic host once and then starts the schedule over. So does
a change of the network while a host is away (`networkChanged()`), at most once in 30 seconds: a change sooner after the
last one waits for the rest of that time unless a try comes earlier anyway (`RemoteRetryPace`). A host with `autoConnect` off never connects on its own: it is skipped at startup and on wake, makes one
attempt when opened or when `reconnectNow(hostID:)` asks, and is not retried after that attempt fails or a connection
drops. Each `RemoteHostModel` passes start, stop, pause, resume and reconnect to its connection in the order they were
called.

The macOS main window draws this model in its sidebar (`Views/AppShell/MultiHostSidebar.swift`). The app calls
`startAutoConnect()` at launch, and its delegate pauses and wakes it with the system's sleep and wake, whichever windows
are open. With no paired computer
`TaskSidebar` draws exactly what it drew before. With one or more it keeps Home, search, personal agents and Pinned (a
remote row names its computer and is dimmed while that computer is offline), then a "This Mac" section, a section per
paired computer with its connection dot, counts, New Task and a menu (Host Settings, archived tasks, a window of its
own, Reconnect, automatic connection, and Remove Computer, which closes the computer's tabs, panes and window first),
and a row to connect another computer. A search also lists the matches of collapsed and offline sections and filters
remote Pinned rows, and each computer keeps its own Chats "Show more". Pin and Archive are dimmed on an offline
computer's rows. Each remote section reads only `RemoteHostDirectory.sidebarHost(_:)` for its own host, and the main
window reads remote tab titles through `RemoteTabTitles`, which changes only when a shown title, harness, status
mark or unread mark does, so a task streaming on one computer redraws only that computer's section.

A remote task opens in the main window as a tab, in a split pane, or in place of the shown task, as a local task does.
`WindowItem.remoteTask` and `SplitPane.remote` hold a `RemoteTaskRef` (the paired host's ID and the task's ID), saved in
`splits.json` as `{"kind": "remoteTask", "remote": {"hostID": ..., "taskID": ...}}` and as a pane's `remote`. An
earlier Yardlet reads such a tab as Home and such a pane as an empty pane. `RemoteInlineTaskView` draws the remote
window's task view with a host badge in its header, keeps the tab and its draft while the computer is away, and says
so when the computer or the task is gone. An inline view never changes `RemoteHostModel.selection`, which belongs to
the computer's own window: each view registers the task it shows with `showTask(_:in:)`, which opens its
conversation and follows its rail; a conversation shown anywhere is not dropped from the six that are kept, one that
nobody could see for 30 seconds is unsubscribed but kept, and catches up when it is shown again
(`RemoteConversationRest`, told by each window through `setSight(_:for:followsSelection:)`), a rail
stops being followed only when no view shows it, and presence counts every view, so two panes and the host's window
on the same computer do not undo each other. A link to another task, a suggestion's Open task and a Codex subagent
open in the main window's tab. Rename, Delete and the other confirmations a sidebar row asks for are shown by the key
main window when the computer's own window is not open. However a computer is removed, from the sidebar, a banner or
its window, each main window closes its tabs and panes, its window and the settings sheet, and resets the new-task
computer. The new-task screen picks the computer to start on from `MultiHostSidebarProjection.Layout.newTaskHosts`;
a task started there opens in the main window from the ID the host returns, every local way into a new task goes back
to this Mac, and a computer that is connecting or cannot start tasks keeps the picker and says why. The command
palette lists remote tasks with their computer's name.

## Documents

Documents in `docs/` describe how Yardlet works now. `docs/design/` holds design records, which are not kept
current.

| Document | What it covers |
| --- | --- |
| [FEATURES](FEATURES.md) | Index of current capabilities by product area, each linked to its owning section |
| [ACCOUNT_SELECTION_UX](ACCOUNT_SELECTION_UX.md) | How the person sees signed-in accounts and picks one for a task |
| [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) | The Yardlet MCP server, its tools, injection per harness, IPC, code locations and security |
| [BOTS](BOTS.md) | The bot engine: definition files, approval of widening changes, revisions, the state store, working folders, running a bot on a harness, and its memory and promise tools |
| [BROWSER_HOST](BROWSER_HOST.md) | The in-window browser on macOS: the CEF host process, the panel, input, accessibility, build and signing |
| [BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) | Browser profiles (shared, named, per task and temporary), cookie copying and import from other browsers |
| [BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) | The vault (Passwords): sign-ins, codes, passkeys and cards, filled without showing values to the model |
| [CALENDAR](CALENDAR.md) | The calendar view over connected Google, Outlook and Apple calendars |
| [CONNECTORS](CONNECTORS.md) | The connector contract: connection types, directory, what harnesses see, storage and each service |
| [CONVERSATION_MEDIA](CONVERSATION_MEDIA.md) | Pictures, video, sound, Mermaid diagrams and widgets shown in a conversation |
| [DESIGN_SYSTEM](DESIGN_SYSTEM.md) | Tokens, semantic colors, component contracts, reference measurements and Mac shortcuts |
| [EXTERNAL_AGENT_BRIDGE](EXTERNAL_AGENT_BRIDGE.md) | `yardlet-mcp --external-client`: local agents outside Yardlet reading tasks and delegating with approval |
| [FILE_REWIND](FILE_REWIND.md) | Turn snapshots and file rewind: which route a harness takes, what a turn records, preview, rewind, reapply, storage and limits |
| [FILES](FILES.md) | Files pane: auto-save, three-way merge conflict resolution, live Markdown editing, external editors and side-panel tab chrome |
| [LINUX_HOST](LINUX_HOST.md) | The headless Linux host, `yardlet host` |
| [MAILBOX](MAILBOX.md) | The mailbox over connected Gmail, Outlook and IMAP accounts |
| [NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md) | Task identity, storage scope, what Yardlet reads from each harness and what it stores |
| [PERFORMANCE_BENCH](PERFORMANCE_BENCH.md) | The performance bench: scenes, numbers, budgets and in-process benchmarks |
| [PERSONAL_AGENTS](PERSONAL_AGENTS.md) | Existing cloud agents in the sidebar, opened as window tabs and split panes |
| [PLATFORM_PORTABILITY](PLATFORM_PORTABILITY.md) | Engine and platform layers, the engine-only build, the Windows app and the portability check |
| [PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md) | Harness, model provider and account connections, and usage per account |
| [REMOTE_PROTOCOL](REMOTE_PROTOCOL.md) | The remote protocol between hosts, the phone and Windows clients, and the relay |
| [SIMULATOR](SIMULATOR.md) | iOS simulators, Android emulators and devices in the side panel |
| [SLEEP_PREVENTION](SLEEP_PREVENTION.md) | Keeping the computer awake while tasks work, and the Mac's lid-closed helper |
| [TOKEN_USAGE](TOKEN_USAGE.md) | Token counts read from Claude Code and Codex transcripts, with plan limits |
| [WINDOWS_APP](WINDOWS_APP.md) | The Windows app for the person who uses it: what it does, its data folders, shortcuts and differences from the Mac |
| [YARDLET_HARNESS_PROTOCOL_V1](YARDLET_HARNESS_PROTOCOL_V1.md) | The request, response and event contract between Yardlet and a harness adapter |
