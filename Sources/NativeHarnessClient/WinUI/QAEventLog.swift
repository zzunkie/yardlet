import Foundation
@preconcurrency import WindowsFoundation

@MainActor
final class QAEventLog {
    static let shared = QAEventLog()
    private nonisolated static let tellsContents = QABackground.isOn
        || ProcessInfo.processInfo.environment["YARDLET_QA_LOG_CONTENTS"] == "1"

    private let handle: FileHandle?
    var isOn: Bool { handle != nil }

    private init() {
        guard let path = ProcessInfo.processInfo.environment["YARDLET_QA_EVENT_LOG"], !path.isEmpty else {
            handle = nil
            return
        }
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
    }

    func write(_ line: String) {
        _ = try? handle?.seekToEnd()
        handle?.write(Data((line + "\n").utf8))
    }

    nonisolated static func masked(_ contents: String, tells: Bool = tellsContents) -> String {
        tells ? contents : "(\(contents.utf16.count) characters)"
    }

    nonisolated static func masked(_ error: any Swift.Error, tells: Bool = tellsContents) -> String {
        if tells { return "\(error)" }
        if let error = error as? WindowsFoundation.Error { return "0x" + String(UInt32(bitPattern: error.hr), radix: 16) }
        let known = error as NSError
        return "\(known.domain) \(known.code)"
    }

    nonisolated static func append(_ line: String) {
        guard let path = ProcessInfo.processInfo.environment["YARDLET_QA_EVENT_LOG"], !path.isEmpty,
              let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        handle.write(Data((line + "\n").utf8))
    }
}
