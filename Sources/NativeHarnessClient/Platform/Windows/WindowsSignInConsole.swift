import Foundation
import WinSDK

final class WindowsSignInConsole {
    struct Failure: LocalizedError {
        let code: DWORD
        var errorDescription: String? { WindowsErrorWords.of(code) ?? L10n.format("Windows error %lld", Int64(code)) }
    }

    private let process: HANDLE

    private init(process: HANDLE) {
        self.process = process
    }

    deinit {
        CloseHandle(process)
    }

    var hasEnded: Bool {
        WaitForSingleObject(process, 0) == 0
    }

    var exitCode: DWORD? {
        var code: DWORD = 0
        return hasEnded && GetExitCodeProcess(process, &code) ? code : nil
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
                                   DWORD(CREATE_NEW_CONSOLE | CREATE_UNICODE_ENVIRONMENT), values.baseAddress,
                                   folder, &startup, &information)
                }
            }
        }
        guard started, let process = information.hProcess else { throw Failure(code: GetLastError()) }
        if let thread = information.hThread { CloseHandle(thread) }
        return WindowsSignInConsole(process: process)
    }
}

enum WindowsBrowser {
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard url.scheme == "https" else { return false }
        return shellOpen(url)
    }

    static func openSignInPage(_ url: URL) -> Bool {
        guard ConnectorOAuth.isSignInPage(url) else { return false }
        return shellOpen(url)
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
        guard !QABackground.holds("opening a page of \(url.host() ?? "?")") else { return true }
        return WindowsOutsideBrowser.open(url)
    }
}
