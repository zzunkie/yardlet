import Foundation
import WinSDK

final class WindowsSignInConsole {
    struct Failure: LocalizedError {
        let code: DWORD
        let program: String?
        var errorDescription: String? { WindowsErrorWords.sentence(code, about: program) }
    }

    private let process: HANDLE
    private let job: HANDLE?

    private init(process: HANDLE, job: HANDLE?) {
        self.process = process
        self.job = job
    }

    deinit {
        CloseHandle(process)
        if let job { CloseHandle(job) }
    }

    var hasEnded: Bool {
        WaitForSingleObject(process, 0) == 0
    }

    var exitCode: DWORD? {
        var code: DWORD = 0
        return hasEnded && GetExitCodeProcess(process, &code) ? code : nil
    }

    func close() {
        if let job { TerminateJobObject(job, 0) }
    }

    private static func makeJob(holding process: HANDLE) -> HANDLE? {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        guard AssignProcessToJobObject(job, process) else {
            CloseHandle(job)
            return nil
        }
        return job
    }

    static func open(_ command: AccountInteractiveCommand) throws -> WindowsSignInConsole {
        let lookup = ExecutableLookup.current
        let environment = lookup.normalized(RuntimeProcessEnvironment.values(
            executableURL: command.executableURL, overrides: command.environment))
        var launch = try NPMCommandShim.launch(command.executableURL, arguments: command.arguments,
                                               searchPath: lookup.searchPath(in: environment), lookup: lookup)
            ?? (command.executableURL, command.arguments)
        if let input = command.initialInput,
           let typed = WindowsTypedCommand.launch(launch.executable, arguments: launch.arguments, typing: input,
                                                  after: command.initialInputTrigger, lookup: lookup) {
            launch = typed
        }
        if command.initialInput == nil, command.operation != .install,
           let kept = WindowsInstallConsole.keepingFailures(launch.executable, arguments: launch.arguments, lookup: lookup) {
            launch = kept
        }
        let isClosedByApp = command.operation == .disconnect && command.initialInput != nil
        let flags = DWORD(CREATE_NEW_CONSOLE | CREATE_UNICODE_ENVIRONMENT | CREATE_DEFAULT_ERROR_MODE
            | (isClosedByApp ? CREATE_SUSPENDED : 0))
        let program = lookup.nativePath(launch.executable)
        var line = Array(WindowsCommandLine.joined([program] + launch.arguments).utf16) + [0]
        var block = WindowsEnvironmentBlock.words(environment)
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var information = PROCESS_INFORMATION()
        let home = lookup.nativePath(FileManager.default.homeDirectoryForCurrentUser)
        let started = program.withCString(encodedAs: UTF16.self) { application in
            home.withCString(encodedAs: UTF16.self) { folder in
                block.withUnsafeMutableBufferPointer { values in
                    CreateProcessW(application, &line, nil, nil, false,
                                   flags, values.baseAddress,
                                   folder, &startup, &information)
                }
            }
        }
        guard started, let process = information.hProcess else {
            throw Failure(code: GetLastError(), program: PathRules.windows.names(program).last)
        }
        let job = isClosedByApp ? makeJob(holding: process) : nil
        if let thread = information.hThread {
            if isClosedByApp { ResumeThread(thread) }
            CloseHandle(thread)
        }
        return WindowsSignInConsole(process: process, job: job)
    }
}

enum WindowsBrowser {
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard url.scheme == "https" else { return false }
        return shellOpen(url)
    }

    static func openSignInPage(_ url: URL) async -> Bool {
        guard ConnectorOAuth.isSignInPage(url) else { return false }
        guard !isHeld(url) else { return true }
        return await withCheckedContinuation { opened in
            WindowsShellOpening.run { opened.resume(returning: WindowsOutsideBrowser.open(url)) }
        }
    }

    @discardableResult
    static func openLink(_ url: URL) -> Bool {
        guard let url = ConversationLinkPolicy.externalURL(url) else { return false }
        return shellOpen(url)
    }

    @discardableResult
    static func openElsewhere(_ url: URL) -> Bool {
        guard WindowsOutsideLink.accepts(url) else { return false }
        return shellOpen(url)
    }

    private static func shellOpen(_ url: URL) -> Bool {
        if !isHeld(url) { WindowsShellOpening.run { _ = WindowsOutsideBrowser.open(url) } }
        return true
    }

    private static func isHeld(_ url: URL) -> Bool {
        QABackground.holds("opening a page of \(url.host() ?? "?")")
    }
}
