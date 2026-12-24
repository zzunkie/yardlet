import Foundation
import WinSDK

enum WindowsRelaunch {
    static func open(_ executable: URL? = Bundle.main.executableURL) -> Bool {
        guard let program = executable?.nativePath else { return false }
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var information = PROCESS_INFORMATION()
        var line = Array(WindowsCommandLine.joined([program]).utf16) + [0]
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
