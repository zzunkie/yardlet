import Foundation
import WinSDK

final class WindowsSignInConsole {
    struct Failure: LocalizedError {
        let code: DWORD
        var errorDescription: String? { "Windows error \(code)" }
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

    static func open(_ command: AccountInteractiveCommand) throws -> WindowsSignInConsole {
        let lookup = ExecutableLookup.current
        let environment = lookup.normalized(RuntimeProcessEnvironment.values(
            executableURL: command.executableURL, overrides: command.environment))
        let launch = try NPMCommandShim.launch(command.executableURL, arguments: command.arguments,
                                               searchPath: lookup.searchPath(in: environment), lookup: lookup)
            ?? (command.executableURL, command.arguments)
        let program = lookup.nativePath(launch.executable)
        var line = Array(WindowsCommandLine.joined([program] + launch.arguments).utf16) + [0]
        var block: [UInt16] = []
        for name in environment.keys.sorted(by: { $0.uppercased() < $1.uppercased() }) {
            block += Array("\(name)=\(environment[name] ?? "")".utf16) + [0]
        }
        block += [0]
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

    private static func shellOpen(_ url: URL) -> Bool {
        let result = url.absoluteString.withCString(encodedAs: UTF16.self) { address in
            "open".withCString(encodedAs: UTF16.self) { verb in
                ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
            }
        }
        return Int(bitPattern: result) > 32
    }
}
