import Foundation
import WinSDK

enum WindowsRelaunch {
    static func open(_ executable: URL? = Bundle.main.executableURL) -> Bool {
        guard let program = executable?.nativePath else { return false }
        return start(program, line: WindowsCommandLine.joined([program]))
    }

    @discardableResult
    static func leaveStartFolder() -> Bool {
        var folder = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        let length = GetSystemDirectoryW(&folder, UINT(folder.count))
        return length > 0 && Int(length) < folder.count && SetCurrentDirectoryW(folder)
    }

    static func start(_ program: String, line: String) -> Bool {
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var information = PROCESS_INFORMATION()
        var line = Array(line.utf16) + [0]
        let started = program.withCString(encodedAs: UTF16.self) {
            CreateProcessW($0, &line, nil, nil, false, DWORD(DETACHED_PROCESS), nil, nil, &startup, &information)
        }
        guard started else { return false }
        _ = AllowSetForegroundWindow(information.dwProcessId)
        CloseHandle(information.hThread)
        CloseHandle(information.hProcess)
        return true
    }
}
