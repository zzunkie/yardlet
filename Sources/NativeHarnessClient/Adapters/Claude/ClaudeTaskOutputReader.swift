import Foundation
import YardletRemote

struct ClaudeTaskOutputReader: Sendable {
    var roots: [URL]
    var limit = 64 * 1024

    init(roots: [URL] = ClaudeTaskOutputReader.defaultRoots, limit: Int = 64 * 1024) {
        self.roots = roots
        self.limit = limit
    }

    static var defaultRoots: [URL] {
        #if os(Windows)
        let name = "claude"
        var bases = [NSTemporaryDirectory()]
        #else
        let name = "claude-\(getuid())"
        var bases = ["/private/tmp", NSTemporaryDirectory()]
        #endif
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CODE_TMPDIR"], !configured.isEmpty {
            bases.insert(configured, at: 0)
        }
        var seen = Set<String>()
        return bases.compactMap { base in
            let url = URL(filePath: base, directoryHint: .isDirectory).appending(path: name, directoryHint: .isDirectory)
                .standardizedFileURL.resolvingSymlinksInPath()
            return seen.insert(url.path(percentEncoded: false)).inserted ? url : nil
        }
    }

    func file(taskID: String, sessionID: String) -> URL? {
        guard Self.isTaskID(taskID), UUID(uuidString: sessionID) != nil else { return nil }
        let manager = FileManager.default
        for root in roots {
            guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles]) else { continue }
            for folder in folders {
                let candidate = folder.appending(path: sessionID, directoryHint: .isDirectory)
                    .appending(path: "tasks", directoryHint: .isDirectory)
                    .appending(path: "\(taskID).output")
                if manager.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
            }
        }
        return nil
    }

    func read(taskID: String, sessionID: String) -> Output? {
        guard let url = file(taskID: taskID, sessionID: sessionID),
              let handle = try? FileHandle.reading(url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        try? handle.seek(toOffset: start)
        var data = (try? handle.readToEnd()) ?? Data()
        if start > 0, let newline = data.firstIndex(of: 0x0A) {
            data = data[data.index(after: newline)...]
        }
        return Output(text: String(decoding: data, as: UTF8.self), isTruncated: start > 0, url: url)
    }

    struct Output: Equatable, Sendable {
        var text: String
        var isTruncated: Bool
        var url: URL
    }

    static func isTaskID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
