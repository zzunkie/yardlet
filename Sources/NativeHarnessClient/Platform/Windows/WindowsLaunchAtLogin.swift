import Foundation
import Observation
import WinSDK

@MainActor
@Observable
final class LaunchAtLogin {
    private(set) var isOn: Bool?
    @ObservationIgnored private let entry: WindowsStartupEntry?

    init(entry: WindowsStartupEntry?) {
        self.entry = entry
        refresh()
    }

    static func live() -> LaunchAtLogin? {
        guard !QABackground.isOn, let command = WindowsStartupEntry.command(for: Bundle.main.executableURL) else { return nil }
        let entry = WindowsStartupEntry(command: command)
        if entry.followMove() { QAEventLog.append("startup entry: leads to this copy again") }
        return LaunchAtLogin(entry: entry)
    }

    func refresh() {
        let now = entry?.isOn
        if isOn != now { isOn = now }
    }

    func set(_ isOn: Bool) -> String? {
        guard let entry else { return L10n.string("Not available in this copy of Yardlet") }
        let isKept = isOn ? entry.add() : entry.remove()
        refresh()
        return isKept ? nil : L10n.string("Windows did not keep this change")
    }
}

struct WindowsStartupEntry {
    static let runKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
    static let approvedKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run"

    var run = runKey
    var approved = approvedKey
    var name = "Yardlet"
    let command: String

    static func command(for executable: URL?, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> String? {
        guard let executable else { return nil }
        let folder = executable.deletingLastPathComponent()
        let launcher = folder.deletingLastPathComponent().appending(path: "Yardlet.exe")
        guard folder.lastPathComponent.lowercased() == "current", exists(launcher) else { return nil }
        return "\"\(launcher.nativePath)\""
    }

    var isOn: Bool {
        guard read(run, kind: DWORD(RRF_RT_REG_SZ)) != nil else { return false }
        return (read(approved, kind: DWORD(RRF_RT_REG_BINARY))?.first ?? 0) & 1 == 0
    }

    func add() -> Bool { write() && delete(approved) }

    func followMove(exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> Bool {
        guard let kept = WindowsRegistry.text(run, name: name), let program = WindowsRegistry.program(of: kept),
              let drive = program.wholeMatch(of: /([A-Za-z]:)[\\\/].*/)?.1,
              "\(drive)\\".withCString(encodedAs: UTF16.self, { GetDriveTypeW($0) }) == UINT(DRIVE_FIXED),
              !exists(URL(filePath: program)) else { return false }
        return write()
    }

    private func write() -> Bool {
        var words = Array(command.utf16) + [0]
        let size = DWORD(words.count * 2)
        let status = run.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { RegSetKeyValueW(HKEY_CURRENT_USER, key, $0, DWORD(REG_SZ), &words, size) }
        }
        return status == ERROR_SUCCESS
    }

    func remove() -> Bool {
        delete(run) && delete(approved)
    }

    func uninstall(_ executable: URL?,
                   exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> String {
        let own = Self.command(for: executable, exists: { _ in true })
        if let kept = WindowsRegistry.text(run, name: name), kept.lowercased() != own?.lowercased(),
           let program = WindowsRegistry.program(of: kept), exists(URL(filePath: program)) {
            return "startup entry: left another copy's"
        }
        return "startup entry: \(remove() ? "removed" : "not removed")"
    }

    private func delete(_ key: String) -> Bool {
        let status = key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { RegDeleteKeyValueW(HKEY_CURRENT_USER, key, $0) }
        }
        return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND
    }

    private func read(_ key: String, kind: DWORD) -> [UInt8]? {
        key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { name in
                var size: DWORD = 0
                guard RegGetValueW(HKEY_CURRENT_USER, key, name, kind, nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
                var bytes = [UInt8](repeating: 0, count: Int(size) + 2)
                size = DWORD(bytes.count)
                guard RegGetValueW(HKEY_CURRENT_USER, key, name, kind, nil, &bytes, &size) == ERROR_SUCCESS else { return nil }
                return Array(bytes.prefix(Int(size)))
            }
        }
    }
}
