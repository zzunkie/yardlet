import AppKit
import Observation
@preconcurrency import SwiftTerm
import SwiftUI

struct TerminalFolderContext {
    let folders: [URL]
    let restart: () -> Void

    func contains(_ folder: URL) -> Bool {
        folders.contains { Project.isSamePath($0, folder) }
    }
}

struct TerminalTabsContext {
    let workspace: TaskWorkspaceState
    let folder: URL
    let launch: ShellLaunchEnvironment
    let taskID: UUID?
}

private struct TerminalSplitHalf<Content: View>: View {
    let session: NativeTerminalSession
    let title: String
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "terminal").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).lineLimit(1).truncationMode(.middle)
                if !session.isRunning {
                    Text(session.statusText).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                ParityIconButton(systemName: "xmark", help: L10n.string("Close tab"), action: onClose)
            }
            .font(.caption)
            .padding(.leading, 12).padding(.trailing, 4)
            .frame(height: 26)
            .background(Color(nsColor: theme[ThemeMode(colorScheme)].background?.nsColor ?? TerminalAppearance.background(isDark: colorScheme == .dark)))
            content()
        }
    }
}

struct TerminalTabMenuActions: Sendable {
    var rename: @MainActor @Sendable (String) -> Void
    var restart: @MainActor @Sendable (String) -> Void
}

struct TerminalPane: View {
    private var workspaceURL: URL { session.workspaceURL }
    var handoff: TerminalCommandRequest?
    var onHandoffDone: (TerminalCommandRequest.ID) -> Void = { _ in }
    let onClose: () -> Void
    var folder: TerminalFolderContext? = nil
    var tabs: TerminalTabsContext? = nil
    var isInSidePanel = false
    var onAttachSelection: ((_ selection: String, _ tabTitle: String) -> Void)? = nil
    @State private var session: NativeTerminalSession
    private let isShared: Bool
    @State private var restarting: NativeTerminalSession?
    @State private var confirmsFolderRestart = false
    @State private var closing: [NativeTerminalSession]?
    @State private var renaming: NativeTerminalSession?
    @State private var renameText = ""
    @State private var hasStarted: Bool
    @FocusState private var isStartFocused: Bool
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @AppStorage(TerminalSharingPreference.key) private var sharesTerminal = true

    init(
        workspaceURL: URL,
        handoff: TerminalCommandRequest? = nil,
        launch: ShellLaunchEnvironment = .userLoginShell(),
        startsAutomatically: Bool = true,
        taskID: UUID? = nil,
        onHandoffDone: @escaping (TerminalCommandRequest.ID) -> Void = { _ in },
        onClose: @escaping () -> Void
    ) {
        self.handoff = handoff
        self.onHandoffDone = onHandoffDone
        self.onClose = onClose
        isShared = false
        _session = State(initialValue: NativeTerminalSession(workspaceURL: workspaceURL, launch: launch, taskID: taskID))
        _hasStarted = State(initialValue: startsAutomatically)
    }

    init(
        session: NativeTerminalSession,
        tabs: TerminalTabsContext? = nil,
        handoff: TerminalCommandRequest? = nil,
        startsAutomatically: Bool = true,
        folder: TerminalFolderContext? = nil,
        onAttachSelection: ((_ selection: String, _ tabTitle: String) -> Void)? = nil,
        onHandoffDone: @escaping (TerminalCommandRequest.ID) -> Void = { _ in },
        isInSidePanel: Bool = false,
        onClose: @escaping () -> Void
    ) {
        self.onAttachSelection = onAttachSelection
        self.isInSidePanel = isInSidePanel
        self.handoff = handoff
        self.onHandoffDone = onHandoffDone
        self.onClose = onClose
        self.folder = folder
        self.tabs = tabs
        isShared = true
        _session = State(initialValue: session)
        _hasStarted = State(initialValue: startsAutomatically || session.hasShell)
    }

    var body: some View {
        let titles = TerminalTabTitle.titles(for: tabs?.workspace.terminals ?? [session])
        VStack(spacing: 0) {
            if isInSidePanel {
                WorkSurfaceHeader(title: L10n.string("Terminal"), systemName: "terminal", workspaceURL: workspaceURL,
                                  onClose: onClose) { EmptyView() }
                tabsHeader(titles: titles)
                    .environment(\.workSurfaceHeaderRow, nil)
            } else {
                tabsHeader(titles: titles)
            }

            if let folder, let target = folder.folders.first, hasStarted, !folder.contains(workspaceURL),
               session.dismissedFolderNotice.map({ !Project.isSamePath($0, target) }) ?? true {
                folderNotice(target)
            }

            if hasStarted {
                if let split = tabs?.workspace.splitTerminal {
                    let layout = isInSidePanel ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        TerminalSplitHalf(session: session, title: title(of: session, in: titles),
                                          onClose: { close([session]) }) {
                            terminalBody(session, titles: titles)
                        }
                        Divider()
                        TerminalSplitHalf(session: split, title: title(of: split, in: titles),
                                          onClose: { close([split]) }) {
                            terminalBody(split, titles: titles)
                        }
                        .onAppear { split.panelAppeared() }
                        .onDisappear { split.panelDisappeared() }
                    }
                } else {
                    terminalBody(session, titles: titles)
                }
            } else {
                VStack(spacing: 10) {
                    Button(L10n.string("Start terminal")) {
                        hasStarted = true
                        tabs?.workspace.terminalStartRequested = true
                        keyboardFocus?.move(to: .terminal)
                    }
                        .buttonStyle(.bordered)
                        .focused($isStartFocused)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ParityTheme.canvas)
            }
        }
        .confirmationDialog(L10n.string("Restart terminal?"), isPresented: Binding(
            get: { restarting != nil }, set: { if !$0 { restarting = nil } }
        )) {
            Button(L10n.string("Restart terminal"), role: .destructive) {
                if let restarting { finishRestarting(restarting) }
                restarting = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { restarting = nil }
        } message: {
            Text(L10n.string(restarting?.foregroundIsUnknown == true
                ? "Restarting clears the terminal's output and stops any commands that are running."
                : "This stops the terminal's running processes and clears its output."))
        }
        .confirmationDialog(L10n.string("Restart terminal?"), isPresented: $confirmsFolderRestart) {
            Button(L10n.string("Restart terminal"), role: .destructive) { folder?.restart() }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string(session.foregroundIsUnknown
                ? "Restarting clears the terminal's output and stops any commands that are running."
                : "This stops the terminal's running processes and clears its output."))
        }
        .confirmationDialog(
            closing.map { TerminalCloseQuestion.title(closing: $0.count) } ?? "",
            isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })
        ) {
            Button(L10n.string((closing?.count ?? 1) > 1 ? "Close terminals" : "Close terminal"), role: .destructive) {
                if let closing { finishClosing(closing) }
                closing = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { closing = nil }
        } message: {
            if let closing { Text(TerminalCloseQuestion.message(closing: closing, titles: titles)) }
        }
        .alert(L10n.string("Rename terminal"), isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField(renaming.map(TerminalTabTitle.defaultTitle) ?? "", text: $renameText)
            Button(L10n.string("Cancel"), role: .cancel) { renaming = nil }
            Button(L10n.string("Rename")) {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                renaming?.name = name.isEmpty ? nil : name
                renaming = nil
            }
        }
        .onAppear {
            if isShared { session.panelAppeared() }
        }
        .onDisappear {
            if isShared { session.panelDisappeared() } else { session.stop() }
        }
        .task(id: handoff?.id) {
            guard let handoff else { return }
            await type(handoff)
        }
        .task(id: keyboardFocus?.request) {
            guard let request = keyboardFocus?.request, request.target == .terminal else { return }
            await Task.yield()
            guard !Task.isCancelled, keyboardFocus?.request == request else { return }
            if hasStarted {
                if session.focus() { keyboardFocus?.consume(request) }
            } else {
                keyboardFocus?.consume(request)
                isStartFocused = true
            }
        }
    }

    private func title(of shell: NativeTerminalSession, in titles: [ObjectIdentifier: String]) -> String {
        titles[ObjectIdentifier(shell)] ?? TerminalTabTitle.defaultTitle(of: shell)
    }

    private func terminalBody(_ shell: NativeTerminalSession, titles: [ObjectIdentifier: String]) -> some View {
        SwiftTermHost(session: shell, isDark: colorScheme == .dark,
                      font: codeFont.nsFont(ofSize: codeFont.size(12, scale: interfaceScale)),
                      attachSelection: attachSelection(title: title(of: shell, in: titles)))
        .id(shell.generation)
        .padding(.horizontal, 10).padding(.bottom, 8)
        .background(Color(nsColor: theme[ThemeMode(colorScheme)].background?.nsColor ?? TerminalAppearance.background(isDark: colorScheme == .dark)))
        .task {
            guard shell.focusesWhenShown else { return }
            shell.focusesWhenShown = false
            await Task.yield()
            _ = shell.focus()
        }
    }

    private func tabsHeader(titles: [ObjectIdentifier: String]) -> some View {
        WorkSurfaceHeader(
            title: titles[ObjectIdentifier(session)] ?? workspaceURL.lastPathComponent,
            systemName: "terminal",
            workspaceURL: workspaceURL,
            status: session.actionError ?? (session.isRunning ? nil : session.statusText),
            statusTint: session.exitCode.map({ $0 != 0 }) == true || session.terminationSignal != nil
                ? .red : .secondary,
            showsPanelControls: !isInSidePanel,
            onClose: tabs == nil ? onClose : { close([session]) }
        ) {
            if let tabs, hasStarted {
                let isSplit = tabs.workspace.splitTerminal != nil
                ParityIconButton(
                    systemName: isSplit ? "rectangle" : isInSidePanel ? "rectangle.split.1x2" : "rectangle.split.2x1",
                    help: L10n.string(isSplit ? "Unsplit Terminal" : "Split Terminal")
                ) {
                    if isSplit {
                        tabs.workspace.unsplitTerminal()
                    } else {
                        tabs.workspace.splitTerminal(in: tabs.folder, launch: tabs.launch, taskID: tabs.taskID)
                    }
                }
            }
        }
        .environment(\.workSurfaceNavigation, tabs.map { navigation($0, titles: titles) })
        .contextMenu {
            if tabs == nil, hasStarted {
                Button(L10n.string("Restart")) { restart(session) }
            }
        }
    }

    private func attachSelection(title: String) -> ((String) -> Void)? {
        guard sharesTerminal, let onAttachSelection else { return nil }
        return { selection in onAttachSelection(selection, title) }
    }

    private func navigation(_ tabs: TerminalTabsContext, titles: [ObjectIdentifier: String]) -> WorkSurfaceNavigation {
        let shells = tabs.workspace.terminals
        let byID = Dictionary(shells.map { (TerminalTabTitle.tabID($0), $0) }, uniquingKeysWith: { first, _ in first })
        return WorkSurfaceNavigation(
            tabs: shells.map { shell in
                WorkSurfaceTab(id: TerminalTabTitle.tabID(shell), title: titles[ObjectIdentifier(shell)] ?? "",
                               systemName: "terminal")
            },
            activeID: TerminalTabTitle.tabID(session),
            choices: [],
            select: { id in
                guard let shell = byID[id] else { return }
                tabs.workspace.showTerminalTab(shell)
                keyboardFocus?.move(to: .terminal)
            },
            open: { _ in },
            closeTab: { id in if let shell = byID[id] { close([shell]) } },
            closeTabs: { ids in close(ids.compactMap { byID[$0] }) },
            closePanel: { onClose() },
            kind: .terminal,
            newTab: WorkSurfaceNewTab(help: L10n.string("New terminal")) {
                tabs.workspace.openTerminalTab(in: tabs.folder, launch: tabs.launch, taskID: tabs.taskID)
                keyboardFocus?.move(to: .terminal)
            },
            terminalMenu: TerminalTabMenuActions(
                rename: { id in
                    guard let shell = byID[id] else { return }
                    renameText = shell.name ?? ""
                    renaming = shell
                },
                restart: { id in if let shell = byID[id] { restart(shell) } }
            )
        )
    }

    private func close(_ shells: [NativeTerminalSession]) {
        guard !shells.isEmpty else { return }
        if shells.contains(where: \.isRunningProgram) { closing = shells } else { finishClosing(shells) }
    }

    private func finishClosing(_ shells: [NativeTerminalSession]) {
        guard let tabs else { return onClose() }
        if !tabs.workspace.closeTerminalTabs(shells) {
            onClose()
        } else {
            keyboardFocus?.move(to: .terminal)
        }
    }

    private func restart(_ shell: NativeTerminalSession) {
        if shell.isRunningProgram { restarting = shell } else { finishRestarting(shell) }
    }

    private func finishRestarting(_ shell: NativeTerminalSession) {
        if let tabs {
            tabs.workspace.terminalStartRequested = true
            tabs.workspace.showTerminalTab(shell)
        }
        shell.restart()
    }

    private func type(_ handoff: TerminalCommandRequest) async {
        if !hasStarted {
            hasStarted = true
        } else if !session.isRunning {
            session.restart()
        }
        _ = await session.runWhenReady(handoff.command)
        guard !Task.isCancelled else { return }
        onHandoffDone(handoff.id)
    }

    private func folderNotice(_ target: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.format("This terminal opened in %@, outside the task's folder.", workspaceURL.lastPathComponent))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.format("Restart in %@", target.lastPathComponent)) {
                if session.isRunningProgram { confirmsFolderRestart = true } else { folder?.restart() }
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .help(target.path(percentEncoded: false))
            ParityIconButton(systemName: "xmark", help: L10n.string("Dismiss")) {
                session.dismissedFolderNotice = target
            }
        }
        .font(.system(size: 11.5 * interfaceScale))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(ParityTheme.subtleFill)
    }
}

@MainActor
enum TerminalCloseQuestion {
    static func title(closing count: Int) -> String {
        count > 1 ? L10n.format("Close %d terminals?", count) : L10n.string("Close terminal?")
    }

    static func message(closing shells: [NativeTerminalSession], titles: [ObjectIdentifier: String]) -> String {
        if shells.contains(where: \.foregroundIsUnknown) {
            return L10n.string(shells.count == 1
                ? "Closing this terminal stops any commands that are running."
                : "Closing these terminals stops any commands that are running.")
        }
        let running = shells.filter(\.isRunningProgram)
        guard running.count == 1, let shell = running.first else {
            return L10n.format("Commands are still running in %d terminals. Closing them stops them.", running.count)
        }
        let name = titles[ObjectIdentifier(shell)] ?? TerminalTabTitle.defaultTitle(of: shell)
        return L10n.format(shells.count > 1 ? "A command is still running in %@. Closing the terminals stops it."
                                            : "A command is still running in %@. Closing the terminal stops it.", name)
    }
}

@MainActor
enum TerminalAppearance {
    static func background(isDark: Bool) -> NSColor {
        isDark ? NativeTerminalSession.backgroundColor : NSColor(calibratedWhite: 0.985, alpha: 1)
    }

    static func foreground(isDark: Bool) -> NSColor {
        isDark ? NativeTerminalSession.foregroundColor : NSColor(calibratedWhite: 0.16, alpha: 1)
    }

    static func palette(isDark: Bool) -> [SwiftTerm.Color] {
        let hex: [UInt32] = isDark
            ? [0x202124, 0xf07178, 0x9ccc65, 0xffcb6b, 0x82aaff, 0xc792ea, 0x89ddff, 0xdadce0,
               0x73777f, 0xff8b92, 0xb5d98a, 0xffdf91, 0xa5c2ff, 0xdbaff5, 0xb0eaff, 0xffffff]
            : [0x202124, 0xb3261e, 0x216e39, 0x805600, 0x174ea6, 0x7839a5, 0x006778, 0x5f6368,
               0x6c7075, 0xc0342b, 0x2b7741, 0x916200, 0x285db0, 0x8645ad, 0x147180, 0x3c4043]
        return hex.map { value in
            SwiftTerm.Color(red: UInt16((value >> 16) & 255) * 257,
                            green: UInt16((value >> 8) & 255) * 257,
                            blue: UInt16(value & 255) * 257)
        }
    }
}

enum TerminalViewer: Hashable {
    case panel
    case remote(String)
}

struct TerminalGrid: Equatable {
    var columns: Int
    var rows: Int
}

@MainActor
@Observable
final class NativeTerminalSession: NSObject, @MainActor TerminalViewDelegate, NativeSurfaceResource {
    static let backgroundColor = NSColor(
        calibratedRed: 20 / 255,
        green: 22 / 255,
        blue: 26 / 255,
        alpha: 1
    )
    static let foregroundColor = NSColor(
        calibratedRed: 218 / 255,
        green: 221 / 255,
        blue: 226 / 255,
        alpha: 1
    )

    let id = UUID()
    private let initialWorkspaceURL: URL
    var workspaceURL: URL { hosting.workspaceURL ?? initialWorkspaceURL }
    var name: String?
    @ObservationIgnored var focusesWhenShown = false
    var number = 1
    private(set) var isRunning = false
    private(set) var actionError: String?
    private(set) var title: String?
    private(set) var currentDirectory: String?
    private(set) var exitCode: Int32?
    private(set) var terminationSignal: Int32?
    private(set) var generation = 0
    var dismissedFolderNotice: URL?
    private(set) var hasEnded = false
    @ObservationIgnored var onEnd: (() -> Void)?

    @ObservationIgnored private var terminalView: TerminalView?
    @ObservationIgnored let hosting: any TerminalHosting
    @ObservationIgnored private var started = false
    var process: LocalProcess? { (hosting as? LocalTerminalHosting)?.process }
    @ObservationIgnored var onOutput: ((ArraySlice<UInt8>) -> Void)?
    @ObservationIgnored var onExit: ((Int32?) -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?
    @ObservationIgnored var onOpenLink: ((URL) -> Void)?
    @ObservationIgnored private(set) var allowsClipboard = true
    @ObservationIgnored private var isRemoteOrigin = false
    @ObservationIgnored var clipboard = TerminalClipboard.system
    @ObservationIgnored private var mirror: TerminalBufferMirror?
    @ObservationIgnored private var columns = 80
    @ObservationIgnored private var rows = 24
    @ObservationIgnored private var viewerSizes: [TerminalViewer: TerminalGrid] = [:]
    @ObservationIgnored private var recentViewers: [TerminalViewer] = []
    @ObservationIgnored private var hostSize: TerminalGrid?
    @ObservationIgnored var onResize: ((TerminalGrid) -> Void)?
    @ObservationIgnored private var lastOutputAt: ContinuousClock.Instant?
    @ObservationIgnored private var shownPanels = 0
    var hasVisiblePanel: Bool { shownPanels > 0 }

    let launch: ShellLaunchEnvironment
    @ObservationIgnored private(set) var taskID: UUID?
    @ObservationIgnored private var registeredShellPID: Int32?

    init(workspaceURL: URL, launch: ShellLaunchEnvironment = .userLoginShell(), taskID: UUID? = nil,
         hosting: (any TerminalHosting)? = nil) {
        self.initialWorkspaceURL = workspaceURL.standardizedFileURL
        self.launch = launch
        self.taskID = taskID
        self.hosting = hosting ?? LocalTerminalHosting(folder: workspaceURL, launch: launch)
        super.init()
        self.hosting.onOutput = { [weak self] in self?.dataReceived(slice: $0) }
        self.hosting.onExit = { [weak self] in self?.processTerminated(exitCode: $0) }
        self.hosting.onReady = { [weak self] in
            guard let self else { return }
            self.isRunning = true
            self.registerShell()
        }
        (self.hosting as? RemoteTerminalHosting)?.onResize = { [weak self] in self?.hostResized($0) }
        NativeSurfaceResourceRegistry.shared.register(self)
    }

    var hasShell: Bool { started }

    func view(make: () -> TerminalView) -> TerminalView {
        if let terminalView { return terminalView }
        let view = make()
        attach(view)
        return view
    }

    func move(toTask id: UUID) {
        guard taskID != id else { return }
        unregisterShell()
        taskID = id
        if isRunning { registerShell() }
    }

    func panelAppeared() {
        shownPanels += 1
    }

    func panelDisappeared() {
        shownPanels = max(0, shownPanels - 1)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shownPanels == 0 else { return }
            self.removeViewer(.panel)
            guard !self.hasEnded, !self.isRunning else { return }
            self.end()
        }
    }

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        stop()
        let onEnd = onEnd
        self.onEnd = nil
        onEnd?()
    }

    private func registerShell() {
        unregisterShell()
        let shellPID = process?.shellPid ?? 0
        guard let taskID, shellPID > 0 else { return }
        TaskProcessRegistry.shared.register(shellPID, owner: .task(taskID))
        registeredShellPID = shellPID
    }

    private func unregisterShell() {
        guard let taskID, let shellPID = registeredShellPID else { return }
        TaskProcessRegistry.shared.unregister(shellPID, owner: .task(taskID))
        registeredShellPID = nil
    }

    func attach(_ view: TerminalView) {
        guard terminalView !== view else { return }
        terminalView = view
        view.terminalDelegate = self
        (view as? NativeTerminalView)?.session = self
        if let mirror {
            view.terminal = mirror.terminal
            mirror.display = view
            let font = view.font
            view.font = font
        }
        sizeChanged(source: view, newCols: view.getTerminal().cols, newRows: view.getTerminal().rows)
        start()
    }

    func start() {
        guard !started, !hasEnded else { return }
        started = true
        if terminalView == nil {
            mirror = TerminalBufferMirror()
            mirror?.sendBytes = { [weak self] bytes in
                guard let self, self.hosting is LocalTerminalHosting else { return }
                self.hosting.send(bytes)
            }
            mirror?.terminal.resize(cols: columns, rows: rows)
        }
        exitCode = nil
        terminationSignal = nil
        actionError = nil
        currentDirectory = workspaceURL.path(percentEncoded: false)
        lastOutputAt = nil
        isRunning = false
        hosting.start()
        isRunning = hosting.isReady
        registerShell()
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        lastOutputAt = .now
        if let terminalView {
            terminalView.feed(byteArray: slice)
            (terminalView.superview as? TerminalViewHost)?.outputArrived()
        } else {
            mirror?.terminal.feed(buffer: slice)
        }
        onOutput?(slice)
    }

    func resize(columns: Int, rows: Int) {
        request(.panel, columns: columns, rows: rows)
    }

    func request(_ viewer: TerminalViewer, columns: Int, rows: Int) {
        let size = TerminalGrid(columns: max(2, min(columns, 500)), rows: max(2, min(rows, 300)))
        guard hosting is LocalTerminalHosting else {
            self.columns = size.columns
            self.rows = size.rows
            hosting.resize(columns: size.columns, rows: size.rows)
            fitEmulator()
            return
        }
        viewerSizes[viewer] = size
        if !recentViewers.contains(viewer) { recentViewers.insert(viewer, at: 0) }
        applyViewerSize()
    }

    func use(_ viewer: TerminalViewer) {
        guard recentViewers.last != viewer else { return }
        recentViewers.removeAll { $0 == viewer }
        recentViewers.append(viewer)
        applyViewerSize()
    }

    func removeViewer(_ viewer: TerminalViewer) {
        guard recentViewers.contains(viewer) else { return }
        viewerSizes[viewer] = nil
        recentViewers.removeAll { $0 == viewer }
        applyViewerSize()
    }

    var size: TerminalGrid { TerminalGrid(columns: columns, rows: rows) }

    private func applyViewerSize() {
        guard hosting is LocalTerminalHosting,
              let viewer = recentViewers.last(where: { viewerSizes[$0] != nil }), let size = viewerSizes[viewer] else { return }
        if size != self.size {
            columns = size.columns
            rows = size.rows
            hosting.resize(columns: size.columns, rows: size.rows)
            onResize?(size)
        }
        fitEmulator()
    }

    private func hostResized(_ size: TerminalGrid) {
        hostSize = size
        fitEmulator()
    }

    var emulatorSize: TerminalGrid {
        hosting is LocalTerminalHosting ? size : hostSize ?? size
    }

    private func fitEmulator() {
        if let host = terminalView?.superview as? TerminalViewHost, host.placesTerminal {
            host.frameTerminal()
            return
        }
        let size = emulatorSize
        guard let emulator = terminalView?.getTerminal() ?? mirror?.terminal,
              emulator.cols != size.columns || emulator.rows != size.rows else { return }
        emulator.resize(cols: size.columns, rows: size.rows)
        terminalView?.needsDisplay = true
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if (source as? NativeTerminalView)?.isAnswering != true { use(.panel) }
        send(data)
    }
    func send(_ data: ArraySlice<UInt8>) {
        guard isRunning else { return }
        actionError = nil
        hosting.send(data)
    }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    var screenRepaint: Data? {
        guard let emulator = terminalView?.getTerminal() ?? mirror?.terminal else { return nil }
        return TerminalRepaint.bytes(of: emulator, cursorHidden: mirror?.cursorHidden ?? false)
    }

    func disableClipboardAccess() { allowsClipboard = false }
    func markRemoteOrigin() { isRemoteOrigin = true; allowsClipboard = false }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link) else { return }
        let remote = isRemoteOrigin || hosting is RemoteTerminalHosting
        let scheme = url.scheme?.lowercased() ?? ""
        let taskLink: Bool = if case .task = ConversationLinkKind(url) { true } else { false }
        if remote, !["http", "https", "file"].contains(scheme), !taskLink {
            actionError = L10n.string("This link is not supported in a remote terminal.")
            return
        }
        if let onOpenLink { onOpenLink(url); return }
        guard hosting is LocalTerminalHosting, !remote || ["http", "https"].contains(scheme) else {
            actionError = L10n.string("Open this address in the remote task's browser.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        guard allowsClipboard, hosting is LocalTerminalHosting else { return }
        clipboard.write(content)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        nil
    }

    func restart() {
        stop()
        generation += 1
    }

    func stop() {
        unregisterShell()
        onStop?()
        hosting.stop()
        started = false
        terminalView = nil
        mirror = nil
        isRunning = false
    }

    func terminateForApplicationShutdown() { stop() }

    func send(_ text: String) { send(Array(text.utf8)[...]) }

    static func pasteText(_ command: String, bracketedPaste: Bool = true) -> String {
        let trimmed = command.trimmingCharacters(in: .newlines)
        guard trimmed.contains(where: \.isNewline), bracketedPaste else { return trimmed }
        return "\u{1B}[200~" + trimmed + "\u{1B}[201~"
    }

    func runWhenReady(_ command: String) async -> Bool {
        guard await waitUntilReady() else {
            actionError = L10n.string("The command was not sent because the shell prompt could not be confirmed.")
            return false
        }
        actionError = nil
        send(Self.pasteText(command, bracketedPaste: terminalView?.getTerminal().bracketedPasteMode ?? mirror?.terminal.bracketedPasteMode ?? false) + "\r")
        return true
    }

    @discardableResult
    func typeWhenReady(
        _ text: String, quietPeriod: Duration = .milliseconds(300), limit: Duration = .seconds(10)
    ) async -> Bool {
        guard await waitUntilReady(quietPeriod: quietPeriod, limit: limit) else { return false }
        send(text)
        return true
    }

    private func waitUntilReady(
        quietPeriod: Duration = .milliseconds(300), limit: Duration = .seconds(10)
    ) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if hosting is RemoteTerminalHosting, await hosting.refreshPromptState() == nil { return false }
            if isAtPrompt, let lastOutputAt, ContinuousClock.now - lastOutputAt >= quietPeriod { break }
            try? await Task.sleep(for: .milliseconds(hosting is RemoteTerminalHosting ? 250 : 50))
        }
        return !Task.isCancelled && isAtPrompt
    }

    private var foregroundProcessGroup: pid_t? { hosting.foregroundProcessGroup }

    var foregroundIsUnknown: Bool { isRunning && hosting is RemoteTerminalHosting }

    var isRunningProgram: Bool {
        guard isRunning else { return false }
        guard let group = foregroundProcessGroup, let shell = hosting.processID else { return isRunning && hosting is RemoteTerminalHosting }
        return group != shell
    }

    var isAtPrompt: Bool {
        isRunning && hosting.isAtPrompt == true
    }

    func focus() -> Bool {
        guard let terminalView, let window = terminalView.window else { return false }
        return window.makeFirstResponder(terminalView)
    }

    var bufferText: String {
        mirror?.terminal.unwrappedText ?? terminalView?.getTerminal().unwrappedText ?? ""
    }

    var statusText: String {
        if let status = hosting.statusMessage { return status }
        if isRunning { return L10n.string("Running") }
        if let terminationSignal { return L10n.format("Stopped by signal %d", terminationSignal) }
        if let exitCode { return L10n.format("Exited (%d)", exitCode) }
        return L10n.string("Stopped")
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if let host = source.superview as? TerminalViewHost, host.placesTerminal {
            host.terminalResizedItself()
            return
        }
        resize(columns: newCols, rows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        self.title = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        currentDirectory = directory
    }

    func processTerminated(exitCode: Int32?) {
        onExit?(exitCode)
        if let status = exitCode {
            let signal = status & 0x7f
            self.exitCode = signal == 0 ? (status >> 8) & 0xff : nil
            terminationSignal = signal != 0 && signal != 0x7f ? signal : nil
        } else {
            self.exitCode = nil
            terminationSignal = nil
        }
        isRunning = false
        unregisterShell()
    }
}

private struct SwiftTermHost: NSViewRepresentable {
    let session: NativeTerminalSession
    let isDark: Bool
    let font: NSFont
    var attachSelection: ((String) -> Void)?

    func makeNSView(context: Context) -> TerminalViewHost {
        let view = session.view {
            let view = NativeTerminalView(
                frame: .zero,
                font: font,
                options: TerminalOptions(cursorStyle: .steadyBlock, scrollback: 5_000)
            )
            view.wantsLayer = true
            view.getTerminal().setCursorStyle(CursorStyle.steadyBlock)
            view.metalBufferingMode = MetalBufferingMode.perFrameAggregated
            try? view.setUseMetal(false)
            return view
        }
        applyAppearance(to: view, colors: context.environment.yardletColorTheme[ThemeMode(context.environment.colorScheme)],
                        coordinator: context.coordinator)
        (view as? NativeTerminalView)?.attachSelection = attachSelection
        return TerminalViewHost(terminal: view)
    }

    func updateNSView(_ nsView: TerminalViewHost, context: Context) {
        let accent = context.environment.yardletColorTheme.accent(in: ThemeMode(context.environment.colorScheme))
        if nsView.terminal.caretColor != accent { nsView.terminal.caretColor = accent }
        applyAppearance(to: nsView.terminal, colors: context.environment.yardletColorTheme[ThemeMode(context.environment.colorScheme)],
                        coordinator: context.coordinator)
        (nsView.terminal as? NativeTerminalView)?.attachSelection = attachSelection
    }

    private func applyAppearance(to view: TerminalView, colors: ThemeColors, coordinator: Coordinator) {
        if coordinator.isDark != isDark || coordinator.colors != colors {
            let background = colors.background?.nsColor ?? TerminalAppearance.background(isDark: isDark)
            view.nativeForegroundColor = colors.text?.nsColor ?? TerminalAppearance.foreground(isDark: isDark)
            view.nativeBackgroundColor = background
            view.layer?.backgroundColor = background.cgColor
            coordinator.colors = colors
        }
        if coordinator.isDark != isDark {
            view.installColors(TerminalAppearance.palette(isDark: isDark))
            coordinator.isDark = isDark
        }
        if coordinator.font != font {
            view.font = font
            coordinator.font = font
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    static func dismantleNSView(_ nsView: TerminalViewHost, coordinator: Coordinator) {
        nsView.unmount()
    }

    @MainActor
    final class Coordinator {
        let session: NativeTerminalSession
        var isDark: Bool?
        var colors: ThemeColors?
        var font: NSFont?

        init(session: NativeTerminalSession) {
            self.session = session
        }
    }
}

final class TerminalViewHost: NSView {
    let terminal: TerminalView
    private var followsCursor = false
    private(set) var placesTerminal = false
    private var isPlacing = false

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: terminal.frame)
        terminal.removeFromSuperview()
        terminal.autoresizingMask = []
        wantsLayer = true
        clipsToBounds = true
        addSubview(terminal)
        terminal.frame = bounds
    }

    required init?(coder: NSCoder) { nil }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard !isPlacing else { return }
        guard bounds.width > 0, bounds.height > 0, let session = (terminal as? NativeTerminalView)?.session,
              let metrics = TerminalCellMetrics(terminal) else {
            placesTerminal = false
            followsCursor = false
            if terminal.frame != bounds { terminal.frame = bounds }
            return
        }
        placesTerminal = true
        let fit = metrics.grid(fitting: bounds.size)
        session.request(.panel, columns: fit.columns, rows: fit.rows)
        frameTerminal(metrics)
    }

    func frameTerminal(_ known: TerminalCellMetrics? = nil) {
        guard !isPlacing, let session = (terminal as? NativeTerminalView)?.session,
              let metrics = known ?? TerminalCellMetrics(terminal) else { return }
        isPlacing = true
        defer { isPlacing = false }
        let target = session.emulatorSize
        guard target != metrics.grid(fitting: bounds.size) else {
            followsCursor = false
            if terminal.frame != bounds { terminal.frame = bounds }
            let emulator = terminal.getTerminal()
            if emulator.cols != target.columns || emulator.rows != target.rows {
                session.request(.panel, columns: emulator.cols, rows: emulator.rows)
            }
            return
        }
        let size = metrics.frameSize(for: target)
        let visibleRows = max(1, Int(bounds.height / metrics.cell.height))
        followsCursor = target.rows > visibleRows
        let top = NSRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height)
        if terminal.frame.size != top.size { terminal.frame = top }
        let firstRow = followsCursor
            ? min(max(0, terminal.getTerminal().getCursorLocation().y - visibleRows + 1), target.rows - visibleRows) : 0
        let frame = top.offsetBy(dx: 0, dy: CGFloat(firstRow) * metrics.cell.height)
        if terminal.frame != frame { terminal.frame = frame }
    }

    func terminalResizedItself() {
        guard !isPlacing else { return }
        place()
    }

    func outputArrived() {
        if followsCursor { frameTerminal() }
    }

    func unmount() {
        guard terminal.superview === self else { return }
        if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: terminal) {
            window.makeFirstResponder(nil)
        }
        terminal.removeFromSuperview()
    }
}

struct TerminalCellMetrics {
    let cell: CGSize
    let reserved: CGFloat

    @MainActor
    init?(_ view: TerminalView) {
        let terminal = view.getTerminal()
        let optimal = view.getOptimalFrameSize().size
        guard terminal.cols > 0, terminal.rows > 0, optimal.height > 0 else { return nil }
        let font = view.font
        let advance = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: view.scrollerStyle)
        let scales = [view.window?.backingScaleFactor, NSScreen.main?.backingScaleFactor, 2, 1].compactMap { $0 }
        for scale in scales {
            let width = max(1, (advance * scale).rounded() / scale)
            let reserved = optimal.width - width * CGFloat(terminal.cols)
            if abs(reserved) < 0.25 || abs(reserved - scroller) < 0.25 {
                cell = CGSize(width: width, height: optimal.height / CGFloat(terminal.rows))
                self.reserved = max(0, reserved)
                return
            }
        }
        return nil
    }

    func grid(fitting size: CGSize) -> TerminalGrid {
        TerminalGrid(columns: max(2, Int((size.width - reserved) / cell.width)), rows: max(2, Int(size.height / cell.height)))
    }

    func frameSize(for grid: TerminalGrid) -> CGSize {
        CGSize(width: cell.width * CGFloat(grid.columns) + reserved + cell.width / 2,
               height: cell.height * CGFloat(grid.rows) + cell.height / 2)
    }
}

private struct TerminalShellLaunchKey: EnvironmentKey {
    static let defaultValue = ShellLaunchEnvironment.userLoginShell()
}

extension EnvironmentValues {
    var terminalShellLaunch: ShellLaunchEnvironment {
        get { self[TerminalShellLaunchKey.self] }
        set { self[TerminalShellLaunchKey.self] = newValue }
    }
}

final class NativeTerminalView: TerminalView {
    private(set) var isAnswering = false

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard session?.hosting is LocalTerminalHosting else { return }
        isAnswering = true
        defer { isAnswering = false }
        super.send(source: source, data: data)
    }

    weak var session: NativeTerminalSession?
    var process: LocalProcess! { session?.process }
    var attachSelection: ((String) -> Void)? { didSet { updateAttachmentMonitor() } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if attachSelection != nil {
            let attach = NSMenuItem(title: L10n.string("Attach Selection to Message"),
                                    action: #selector(attachSelectionToMessage(_:)), keyEquivalent: MacShortcut.attachSelection.binding.map { String($0.key.character) } ?? "")
            attach.keyEquivalentModifierMask = MacShortcut.attachSelection.binding?.modifiers.shortcutFlags ?? []
            attach.target = self
            menu.addItem(attach)
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: L10n.string("Copy"), action: #selector(copy(_:)), keyEquivalent: "c").target = self
        menu.addItem(withTitle: L10n.string("Paste"), action: #selector(paste(_:)), keyEquivalent: "v").target = self
        menu.addItem(withTitle: L10n.string("Select All"), action: #selector(selectAll(_:)), keyEquivalent: "a").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.string("Clear"), action: #selector(clearTerminal(_:)), keyEquivalent: "k").target = self
        return menu
    }

    @objc func clearTerminal(_ sender: Any?) {
        let terminal = getTerminal()
        if !terminal.isCurrentBufferAlternate {
            let row = terminal.getCursorLocation().y
            if row > 0 { feed(text: "\u{1b}[\(row)S\u{1b}[\(row)A") }
        }
        terminal.clearScrollback()
        selectNone()
    }

    private var attachmentMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAttachmentMonitor()
    }

    private func updateAttachmentMonitor() {
        let watches = window != nil && attachSelection != nil && MacShortcut.attachSelection.isCustomized
            && MacShortcut.attachSelection.binding?.modifiers.contains(.command) == false
        if !watches, let attachmentMonitor {
            NSEvent.removeMonitor(attachmentMonitor)
            self.attachmentMonitor = nil
        } else if watches && attachmentMonitor == nil {
            attachmentMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.firstResponder === self,
                      !self.hasMarkedText(), MacShortcut.attachSelection.matches(MacShortcutEvent(event)) else { return event }
                self.attachSelectionToMessage(nil)
                return nil
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachSelection != nil, window?.firstResponder === self,
           MacShortcut.attachSelection.matches(MacShortcutEvent(event)) {
            attachSelectionToMessage(nil)
            return true
        }
        if window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
           event.commandShortcutKey == "k" {
            clearTerminal(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(attachSelectionToMessage(_:)) { return selectionActive }
        if item.action == #selector(copy(_:)) { return selectionActive }
        if item.action == #selector(paste(_:)) { return NSPasteboard.general.availableType(from: [.string]) != nil }
        if item.action == #selector(selectAll(_:)) || item.action == #selector(clearTerminal(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    @objc func attachSelectionToMessage(_ sender: Any?) {
        guard let text = getSelection(), !text.isEmpty else { return NSSound.beep() }
        attachSelection?(text)
    }
}

@MainActor
enum TerminalSelectionText {
    static func attach(_ selection: String, from title: String, to draft: some ComposerDraftEditing) {
        let text = appending(selection, from: title, to: draft.text)
        draft.text = text
        draft.rememberSelection(NSRange(location: text.utf16.count, length: 0), in: text)
    }

    static func appending(_ selection: String, from title: String, to text: String) -> String {
        let body = selection.trimmingCharacters(in: .newlines)
        var fence = "```"
        while body.contains(fence) { fence += "`" }
        let block = L10n.format("Terminal (%@):", title) + "\n" + fence + "\n" + body + "\n" + fence + "\n"
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
        guard !kept.isEmpty else { return block }
        return kept + (kept.hasSuffix("\n\n") ? "" : kept.hasSuffix("\n") ? "\n" : "\n\n") + block
    }
}
