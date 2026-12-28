import Foundation
@preconcurrency import SwiftTerm

struct SignInProgress: Equatable {
    var operation = AccountConnectionOperation.connect
    var phase = AccountConnectionPhase.preparing
    var page: URL?
    var code: String?
    var asksForTyping = false

    var title: String { phase.title(of: operation) }
}

@MainActor
final class WindowsSignInSession {
    struct Unavailable: LocalizedError {
        let reason: String?
        var errorDescription: String? { reason }
    }

    static let size = TerminalGrid(columns: 240, rows: 50)
    private static let typingDelay: Duration = .milliseconds(1500)
    private static let answerDelay: Duration = .milliseconds(200)
    private static let readingPause: Duration = .milliseconds(100)
    private static let endPatience: Duration = .seconds(5)

    let terminal: NativeTerminalSession
    private(set) var progress: SignInProgress
    private(set) var hasEnded = false
    var onChange: @MainActor (SignInProgress) -> Void = { _ in }
    private let command: AccountInteractiveCommand
    private var pendingInput: String?
    private var typing: Task<Void, Never>?
    private var isReading = false
    private var closing: Task<Void, Never>?

    private init(_ command: AccountInteractiveCommand, launch: ShellLaunchEnvironment) {
        self.command = command
        progress = SignInProgress(operation: command.operation)
        pendingInput = command.initialInput
        terminal = NativeTerminalSession(workspaceURL: FileManager.default.homeDirectoryForCurrentUser, launch: launch, endsTree: true)
        terminal.disableClipboardAccess()
        terminal.resize(columns: Self.size.columns, rows: Self.size.rows)
        terminal.onOutput = { [weak self] _ in self?.readSoon() }
        terminal.onExit = { [weak self] _ in self?.ended() }
    }

    static func open(_ command: AccountInteractiveCommand) async throws -> WindowsSignInSession {
        let session = WindowsSignInSession(command, launch: try launch(command))
        session.terminal.start()
        await session.terminal.finishStarting()
        guard session.terminal.isRunning || session.terminal.exitCode != nil else {
            session.terminal.end()
            throw Unavailable(reason: session.terminal.startFailure)
        }
        session.show()
        session.typeWhenReady()
        return session
    }

    static func launch(_ command: AccountInteractiveCommand, lookup: ExecutableLookup = .current) throws -> ShellLaunchEnvironment {
        let environment = lookup.normalized(RuntimeProcessEnvironment.values(
            executableURL: command.executableURL, overrides: command.environment))
        let launch = try NPMCommandShim.launch(command.executableURL, arguments: command.arguments,
                                               searchPath: lookup.searchPath(in: environment), lookup: lookup)
            ?? (command.executableURL, command.arguments)
        return ShellLaunchEnvironment(executable: lookup.nativePath(launch.executable), arguments: launch.arguments,
                                      overrides: environment, isWhole: true)
    }

    var exitCode: UInt32? { hasEnded ? terminal.exitCode.map(UInt32.init(bitPattern:)) : nil }

    var hasWords: Bool { terminal.bufferText.contains { !$0.isWhitespace && $0 != "\0" } }

    func close() async {
        typing?.cancel()
        pendingInput = nil
        hasEnded = true
        let closing = closing ?? Task { [terminal] in
            await terminal.stopAndWait(atMost: Self.endPatience)
            terminal.end()
        }
        self.closing = closing
        await closing.value
    }

    private func ended() {
        typing?.cancel()
        pendingInput = nil
        read()
        hasEnded = true
    }

    private func typeWhenReady() {
        guard command.initialInputTrigger == nil, let input = pendingInput else { return }
        type(input, after: Self.typingDelay)
    }

    private func type(_ input: String, after delay: Duration) {
        pendingInput = nil
        typing = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.terminal.send(input)
        }
    }

    private func readSoon() {
        guard !isReading else { return }
        isReading = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.readingPause)
            guard let self else { return }
            self.isReading = false
            if !self.hasEnded { self.read() }
        }
    }

    private func read() {
        let shown = terminal.bufferText
        if let input = pendingInput, let trigger = command.initialInputTrigger, shown.contains(trigger) {
            type(input, after: Self.answerDelay)
        }
        progress = Self.progress(progress, reading: shown, links: Self.links(in: terminal.screen.terminal),
                                 columns: terminal.size.columns, of: command)
        show()
    }

    private func show() { onChange(progress) }

    static func progress(_ progress: SignInProgress, reading shown: String, links: [URL], columns: Int,
                         of command: AccountInteractiveCommand) -> SignInProgress {
        var next = progress
        let output = AccountLoginController.joiningAddresses(in: shown, columns: columns)
        next.page = AccountLoginController.signInPage(
            in: ([output] + links.map(\.absoluteString)).joined(separator: "\n"), after: progress.page)
        next.code = progress.code ?? AccountLoginController.firstDeviceCode(in: shown)
        next.phase = AccountLoginController.runningPhase(command.interaction, page: next.page, output: shown,
                                                         automaticPrompt: command.initialInputTrigger,
                                                         opensBrowser: command.opensBrowser)
        next.asksForTyping = (command.interaction == .terminalRequired && command.initialInput == nil)
            || AccountLoginController.outputRequiresInput(shown, automaticPrompt: command.initialInputTrigger)
        return next
    }

    static func links(in terminal: Terminal) -> [URL] {
        var found: [String] = []
        var row = terminal.buffer.totalLinesTrimmed
        while let line = terminal.getScrollInvariantLine(row: row) {
            for column in 0..<min(line.count, terminal.cols) where line[column].hasPayload {
                if let payload = line[column].getPayload() as? String, payload != found.last { found.append(payload) }
            }
            row += 1
        }
        return found.compactMap { payload in
            payload.firstIndex(of: ";").flatMap { URL(string: String(payload[payload.index(after: $0)...])) }
        }.filter { $0.scheme == "https" }
    }
}
