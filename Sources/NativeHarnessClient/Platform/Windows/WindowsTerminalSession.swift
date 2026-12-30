import Foundation
import Observation
@preconcurrency import SwiftTerm

@MainActor
@Observable
final class NativeTerminalSession: NativeSurfaceResource {
    let id = UUID()
    let launch: ShellLaunchEnvironment
    @ObservationIgnored let hosting: (any TerminalHosting)?
    private let folder: URL
    var name: String?
    var number = 1
    var dismissedFolderNotice: URL?
    private(set) var isRunning = false
    private var starting: UUID?
    private(set) var hasEnded = false
    private(set) var exitCode: Int32?
    private(set) var terminationSignal: Int32?
    private(set) var actionError: String?
    private(set) var startFailure: String?
    private(set) var generation = 0
    @ObservationIgnored var focusesWhenShown = false
    @ObservationIgnored var onEnd: (() -> Void)?
    @ObservationIgnored var onOutput: ((ArraySlice<UInt8>) -> Void)?
    @ObservationIgnored var onExit: ((Int32?) -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?
    @ObservationIgnored var onResize: ((TerminalGrid) -> Void)?
    @ObservationIgnored var onOpenLink: ((URL) -> Void)?
    @ObservationIgnored var outputConsumer: (@Sendable (TerminalStreamUpdate) async -> Void)?
    @ObservationIgnored private(set) var allowsClipboard = true
    @ObservationIgnored private(set) var screen: WindowsTerminalScreen
    @ObservationIgnored private(set) var size = TerminalGrid(columns: 80, rows: 24)
    @ObservationIgnored private var viewers = TerminalViewerSizes()
    @ObservationIgnored private var sizePace = TerminalSizePace()
    @ObservationIgnored private var waitingSize: (viewer: TerminalViewer, size: TerminalGrid)?
    @ObservationIgnored private var sizeWait: Task<Void, Never>?
    @ObservationIgnored private var displays: [ObjectIdentifier: Display] = [:]
    @ObservationIgnored private var isRemoteOrigin = false
    @ObservationIgnored private var keyRecords = KeyRecordRequests()
    @ObservationIgnored private var hostSize: TerminalGrid?
    @ObservationIgnored private var isPointing = false
    @ObservationIgnored private var releasedButton = 0
    @ObservationIgnored private var taskID: UUID?
    @ObservationIgnored private var console: WindowsPseudoConsole?
    @ObservationIgnored private var output: TerminalOutputBuffer?
    @ObservationIgnored private var consumedOutput: TerminalOutputBuffer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var shellOpenedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastOutputAt: ContinuousClock.Instant?
    @ObservationIgnored private var commandSentAt: ContinuousClock.Instant?
    @ObservationIgnored private var typing: Task<Bool, Never>?
    @ObservationIgnored private var registeredShell: Int32?
    @ObservationIgnored private var typedEarly: [UInt8] = []
    @ObservationIgnored private var startWaits: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let isQuick: (URL) -> Bool
    @ObservationIgnored private let endsTree: Bool

    private static let firstPromptLimit = Duration.seconds(45)

    struct Display {
        let changed: @MainActor () -> Void
        let copy: @MainActor (String) -> Void
        var ring: @MainActor () -> Void = {}
    }

    init(workspaceURL: URL, launch: ShellLaunchEnvironment = .userLoginShell(), taskID: UUID? = nil,
         hosting: (any TerminalHosting)? = nil, endsTree: Bool = false, isQuick: @escaping (URL) -> Bool = { DiskLook.isQuick($0) }) {
        folder = workspaceURL
        self.isQuick = isQuick
        self.endsTree = endsTree
        self.launch = launch
        self.taskID = taskID
        self.hosting = hosting
        screen = WindowsTerminalScreen(size: size)
        hosting?.onOutput = { [weak self] in self?.feed(Array($0)) }
        hosting?.onExit = { [weak self] in self?.hostEnded($0) }
        hosting?.onReady = { [weak self] in
            self?.isRunning = true
            self?.screenChanged()
        }
        (hosting as? RemoteTerminalHosting)?.onResize = { [weak self] in self?.hostResized($0) }
        NativeSurfaceResourceRegistry.shared.register(self)
    }

    var workspaceURL: URL { hosting?.workspaceURL ?? folder }

    var hasShell: Bool { started }

    var isStarting: Bool { starting != nil }

    var hostStatus: String? { hosting?.statusMessage }

    var foregroundIsUnknown: Bool { isRunning && hosting != nil }

    var hasVisiblePanel: Bool { !displays.isEmpty }

    var bufferText: String { screen.terminal.unwrappedText }

    var screenRepaint: Data? {
        guard started else { return nil }
        return TerminalRepaint.bytes(of: screen.terminal, cursorHidden: screen.isCursorHidden)
            + Data("\u{1B}[?9001\(takesKeyRecords ? "h" : "l")".utf8)
    }

    var takesKeyRecords: Bool { keyRecords.isOn }

    var statusText: String {
        if let hostStatus { return hostStatus }
        if isRunning { return L10n.string("Running") }
        if isStarting { return L10n.string("Starting…") }
        if let terminationSignal { return L10n.format("Stopped by signal %d", terminationSignal) }
        if let exitCode { return L10n.format("Exited (%@)", HarnessAdapterError.shown(exitCode)) }
        return L10n.string("Stopped")
    }

    var isRunningProgram: Bool {
        if hosting != nil { return isRunning }
        guard isRunning, let console else { return false }
        return WindowsProcessAncestry.hasConsoleChild(console.processID)
    }

    var shellInFront: TerminalShell? {
        guard hosting == nil else { return nil }
        return .inFront(of: launch.executable, process: isRunning ? console?.processID : nil,
                        newestChild: WindowsProcessAncestry.newestConsoleChild)
    }

    var isAtPrompt: Bool {
        if let hosting { return isRunning && hosting.isAtPrompt == true }
        return isRunning && screen.terminal.getCursorLocation().x > 0 && !isRunningProgram
    }

    func move(toTask id: UUID) {
        guard taskID != id else { return }
        unregisterShell()
        taskID = id
        registerShell()
    }

    func disableClipboardAccess() { allowsClipboard = false }

    func markRemoteOrigin() {
        isRemoteOrigin = true
        allowsClipboard = false
    }

    func opens(_ link: URL) -> Bool {
        guard isRemoteOrigin else { return true }
        return switch ConversationLinkKind(link) {
        case .task, .web, .file: true
        case .place, .other: false
        }
    }

    func leads(to link: URL) -> Bool {
        opens(link) && (onOpenLink != nil || ConversationLinkPolicy.externalURL(link) != nil)
    }

    func open(_ link: URL, elsewhere: @MainActor (URL) -> Void) {
        guard opens(link) else {
            actionError = L10n.string("This link is not supported in a remote terminal.")
            return
        }
        actionError = nil
        if let onOpenLink { onOpenLink(link) } else { elsewhere(link) }
    }

    func show(on viewer: AnyObject, _ display: Display) { displays[ObjectIdentifier(viewer)] = display }

    func hide(from viewer: AnyObject) {
        let id = ObjectIdentifier(viewer)
        settleSize()
        displays[id] = nil
        Task {
            if displays[id] == nil { removeViewer(.view(id)) }
        }
    }

    private func screenChanged() {
        for display in displays.values { display.changed() }
    }

    func start() {
        guard !started, !hasEnded else { return }
        settleSize()
        started = true
        exitCode = nil
        terminationSignal = nil
        actionError = nil
        startFailure = nil
        lastOutputAt = nil
        commandSentAt = nil
        keyRecords = KeyRecordRequests()
        hostSize = nil
        screen = WindowsTerminalScreen(size: size)
        screen.onAnswer = { [weak self] in self?.answer($0) }
        screen.onCopy = { [weak self] in
            if self?.allowsClipboard == true { self?.displays.values.first?.copy($0) }
        }
        defer { screenChanged() }
        if let hosting {
            hosting.start()
            isRunning = hosting.isReady
            return
        }
        let launch = launch, environment = launch.windowsEnvironment(), size = size, place = workspaceURL, endsTree = endsTree
        let open: @Sendable () -> Result<WindowsPseudoConsole, any Error> = {
            Result {
                do {
                    return try WindowsPseudoConsole(program: launch.executable, arguments: launch.arguments, environment: environment,
                                                    folder: ExecutableLookup.current.nativePath(place), size: size,
                                                    endsTree: endsTree)
                } catch {
                    guard DiskLook.holdsFolder(place) else { throw UnreachableFolder(folder: place) }
                    throw error
                }
            }
        }
        guard !isQuick(place) else { return take(open()) }
        let key = UUID()
        starting = key
        Task {
            let opened = await DiskLook.wait(at: place, open)
            guard starting == key else {
                if case let .success(console) = opened { console.discard() }
                return
            }
            endStarting()
            take(opened)
            if self.size != size { console?.resize(self.size) }
            send(typedEarly)
            typedEarly = []
            screenChanged()
        }
    }

    func finishStarting() async {
        guard isStarting else { return }
        await withCheckedContinuation { startWaits.append($0) }
    }

    private func endStarting() {
        starting = nil
        let waits = startWaits
        startWaits = []
        for wait in waits { wait.resume() }
    }

    private func take(_ opened: Result<WindowsPseudoConsole, any Error>) {
        switch opened {
        case let .success(console):
            let output = TerminalOutputBuffer()
            self.console = console
            self.output = output
            shellOpenedAt = .now
            isRunning = true
            registerShell()
            console.follow { [weak self] bytes in
                guard output.append(bytes) else { return }
                Task { @MainActor in self?.show(output) }
            } exit: { [weak self] code in
                Task { @MainActor in self?.shellEnded(output, code: code) }
            }
        case let .failure(error):
            startFailure = error.localizedDescription
            actionError = startFailure
        }
    }

    func send(_ bytes: [UInt8]) {
        if isStarting { return typedEarly += bytes }
        guard isRunning || (hosting as? RemoteTerminalHosting)?.isOpening == true, !bytes.isEmpty else { return }
        actionError = nil
        if let hosting { hosting.send(bytes[...]) } else { console?.write(bytes) }
    }

    private func answer(_ answer: ArraySlice<UInt8>) {
        let bytes = TerminalMouse.released(releasedButton, in: answer)
        if let hosting {
            guard isPointing, isRunning else { return }
            if let remote = hosting as? RemoteTerminalHosting { remote.point(bytes) } else { hosting.send(bytes) }
        } else {
            console?.write(Array(bytes))
        }
    }

    func point(from viewer: TerminalViewer = .panel, takesOver: Bool = true, releasing button: Int = 0,
               _ report: (Terminal) -> Void) {
        if takesOver { use(viewer) }
        isPointing = true
        releasedButton = button
        report(screen.terminal)
        releasedButton = 0
        isPointing = false
    }

    func send(_ bytes: ArraySlice<UInt8>) { send(Array(bytes)) }

    func send(_ text: String) { send(Array(text.utf8)) }

    func tell(_ words: String) { actionError = words }

    func type(_ bytes: [UInt8], from viewer: TerminalViewer = .panel) {
        use(viewer)
        send(bytes)
    }

    func clear(from viewer: TerminalViewer = .panel) {
        let terminal = screen.terminal, row = terminal.getCursorLocation().y
        defer { terminal.clearScrollback() }
        guard !terminal.isCurrentBufferAlternate else { return }
        guard hosting == nil || takesKeyRecords else {
            if row > 0 { terminal.feed(text: "\u{1B}[\(row)S\u{1B}[\(row)A") }
            return
        }
        let clearsItself = hosting != nil || Self.isPowerShell(launch.executable) && !WindowsPseudoConsole.isScreenReaderOn
        if isAtPrompt, clearsItself { return type([0x0C], from: viewer) }
        screen.clearAboveCursor()
    }

    func resize(columns: Int, rows: Int) { request(.panel, columns: columns, rows: rows) }

    func request(_ viewer: TerminalViewer, columns: Int, rows: Int) {
        viewers.request(viewer, TerminalGrid.allowed(columns: columns, rows: rows))
        applyViewerSize()
    }

    func requestSoon(_ viewer: TerminalViewer, columns: Int, rows: Int) {
        if let waitingSize, waitingSize.viewer != viewer { settleSize() }
        let next = TerminalGrid.allowed(columns: columns, rows: rows), before = screen.terminal.cols
        screen.countScrolledRows()
        sizeWait?.cancel()
        guard sizePace.waits(from: before, to: next.columns, scrollback: screen.scrolledRows) else {
            waitingSize = nil
            request(viewer, columns: columns, rows: rows)
            if before != next.columns { sizePace.changed() }
            return
        }
        waitingSize = (viewer, next)
        sizePace.changed()
        sizeWait = Task { [weak self] in
            try? await Task.sleep(for: TerminalSizePace.pause)
            if !Task.isCancelled { self?.settleSize() }
        }
    }

    private func settleSize() {
        sizeWait?.cancel()
        guard let next = waitingSize else { return }
        waitingSize = nil
        request(next.viewer, columns: next.size.columns, rows: next.size.rows)
        sizePace.changed()
    }

    func bringForward(_ viewer: TerminalViewer) {
        settleSize()
        viewers.bringForward(viewer)
        applyViewerSize()
    }

    func use(_ viewer: TerminalViewer) {
        settleSize()
        if viewers.use(viewer) { applyViewerSize() }
    }

    func removeViewer(_ viewer: TerminalViewer) {
        if viewers.remove(viewer) { applyViewerSize() }
    }

    private func applyViewerSize() {
        guard let next = viewers.shown, next != size || hosting != nil else { return }
        size = next
        if let hosting {
            hosting.resize(columns: next.columns, rows: next.rows)
            return fitScreen(to: hostSize ?? next)
        }
        console?.resize(next)
        onResize?(next)
        fitScreen(to: next)
    }

    private func hostResized(_ size: TerminalGrid) {
        hostSize = size
        fitScreen(to: size)
    }

    private func fitScreen(to size: TerminalGrid) {
        guard screen.terminal.cols != size.columns || screen.terminal.rows != size.rows else { return }
        screen.terminal.resize(cols: size.columns, rows: size.rows)
        screenChanged()
    }

    func runWhenReady(_ command: String, isWanted: @escaping () -> Bool = { true }) async -> Bool {
        let before = typing
        let next = Task {
            _ = await before?.value
            return await typeWhenReady(command, isWanted: isWanted)
        }
        typing = next
        return await next.value
    }

    private func typeWhenReady(_ command: String, isWanted: () -> Bool) async -> Bool {
        guard await waitUntilReady(isWanted: isWanted) else {
            if isWanted(), isRunning || actionError == nil {
                actionError = L10n.string("The command was not sent because the shell prompt could not be confirmed.")
            }
            return false
        }
        let isBracketed = screen.terminal.bracketedPasteMode
        guard let text = isBracketed ? command : Self.typed(command, in: hosting == nil ? launch.executable : nil) else {
            actionError = L10n.string(
                "The command was not sent because it has characters this shell would take for keys, such as tabs.")
            return false
        }
        actionError = nil
        commandSentAt = .now
        send(Self.pasted(text, bracketed: isBracketed) + "\r")
        return true
    }

    static func typed(_ command: String, in shell: String?) -> String? {
        guard command.unicodeScalars.contains(where: PowerShellText.isKey) else { return command }
        return shell.map(isPowerShell) == true ? "Invoke-Expression " + PowerShellText.typed(command) : nil
    }

    private static func isPowerShell(_ program: String) -> Bool {
        ["pwsh", "powershell"].contains(ExecutableLookup.current.programName(of: program).lowercased())
    }

    static func pasted(_ text: String, bracketed: Bool) -> String {
        let lines = text.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        guard bracketed, lines.unicodeScalars.contains(where: { $0 == "\r" || PowerShellText.isKey($0) }) else { return lines }
        let kept = String(lines.unicodeScalars.filter { $0 != "\u{1B}" && $0 != "\u{9B}" })
        return "\u{1B}[200~" + kept + "\u{1B}[201~"
    }

    func restart() {
        stop()
        generation += 1
        start()
    }

    func stop() {
        unregisterShell()
        onStop?()
        output?.close()
        output = nil
        hosting?.stop()
        console?.stop()
        console = nil
        started = false
        endStarting()
        typedEarly = []
        isRunning = false
    }

    func stopAndWait(atMost patience: Duration) async {
        let console = console
        stop()
        let limit = ContinuousClock.now + patience
        while let console, !console.hasEnded, ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func terminateForApplicationShutdown() {
        (hosting as? RemoteTerminalHosting)?.stream.leave()
        if endsTree { console?.endNow() }
        stop()
    }

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        stop()
        let onEnd = onEnd
        self.onEnd = nil
        onEnd?()
    }

    private func show(_ output: TerminalOutputBuffer) {
        guard output === self.output, output !== consumedOutput else { return }
        let next = output.take(atMost: 65_536)
        feed(next.bytes)
        if let outputConsumer, !next.bytes.isEmpty {
            consumedOutput = output
            Task {
                await outputConsumer(.output(Data(next.bytes)))
                if consumedOutput === output { consumedOutput = nil }
                show(output)
            }
        } else if next.hasMore {
            Task { show(output) }
        }
    }

    private func feed(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        keyRecords.follow(bytes)
        lastOutputAt = .now
        screen.terminal.feed(byteArray: bytes)
        screen.countScrolledRows()
        if screen.takeBell() { displays.values.first?.ring() }
        onOutput?(bytes[...])
        screenChanged()
    }

    private func shellEnded(_ output: TerminalOutputBuffer, code: Int32) {
        guard output === self.output else { return }
        feed(output.take(atMost: .max).bytes)
        exitCode = code
        isRunning = false
        unregisterShell()
        screenChanged()
        let status = Self.waitStatus(ofExit: code)
        onExit?(status)
        if let outputConsumer { Task { await outputConsumer(.exited(status)) } }
    }

    private func hostEnded(_ status: Int32?) {
        onExit?(status)
        let signal = status.map { $0 & 0x7f }
        exitCode = signal == 0 ? status.map { ($0 >> 8) & 0xff } : nil
        terminationSignal = signal.flatMap { $0 != 0 && $0 != 0x7f ? $0 : nil }
        isRunning = false
        screenChanged()
    }

    nonisolated static func waitStatus(ofExit code: Int32) -> Int32 {
        let low = code & 0xff
        return (code != 0 && low == 0 ? 1 : low) << 8
    }

    private func waitUntilReady(isWanted: () -> Bool, quietPeriod: Duration = .milliseconds(300),
                                limit: Duration = .seconds(10)) async -> Bool {
        var deadline = ContinuousClock.now + limit
        while true {
            if let shellOpenedAt, commandSentAt == nil { deadline = max(deadline, shellOpenedAt + Self.firstPromptLimit) }
            guard ContinuousClock.now < deadline, !Task.isCancelled, isWanted() else { return false }
            if isStarting { deadline = .now + Self.firstPromptLimit }
            if hasEnded || (hosting == nil && started && !isRunning && !isStarting) { return false }
            if let hosting, await hosting.refreshPromptState() == nil { return false }
            if let lastOutputAt, commandSentAt.map({ $0 < lastOutputAt }) ?? true,
               ContinuousClock.now - lastOutputAt >= quietPeriod, isAtPrompt { return true }
            try? await Task.sleep(for: .milliseconds(hosting == nil ? 50 : 250))
        }
    }

    private func registerShell() {
        unregisterShell()
        guard isRunning, let taskID, let console else { return }
        TaskProcessRegistry.shared.register(console.processID, owner: .task(taskID))
        registeredShell = console.processID
    }

    private func unregisterShell() {
        guard let taskID, let registeredShell else { return }
        TaskProcessRegistry.shared.unregister(registeredShell, owner: .task(taskID))
        self.registeredShell = nil
    }
}
