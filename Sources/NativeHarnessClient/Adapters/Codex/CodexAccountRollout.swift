import Foundation
#if os(Windows)
import WinSDK
#elseif os(Linux)
import Glibc
#endif

enum CodexAccountRollout {
    enum Failure: LocalizedError {
        case missing, ambiguous, unsafe, busy

        var errorDescription: String? {
            switch self {
            case .missing: L10n.string("Codex couldn't find the saved conversation in this account.")
            case .ambiguous: L10n.string("This account has more than one copy of the Codex conversation.")
            case .unsafe: L10n.string("Codex can't safely copy the conversation between these folders.")
            case .busy: L10n.string("Another process is using this Codex conversation. Try again when it finishes.")
            }
        }
    }

    static func waitForWriter(threadID: String, in home: URL) async throws {
        guard let uuid = UUID(uuidString: threadID) else { throw Failure.unsafe }
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            do {
                try withIdleWriter(uuid.uuidString.lowercased(), in: home) {}
                return
            } catch Failure.busy where ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    static func copy(threadID: String, from source: URL, to destination: URL, archived: Bool = false) throws {
        guard let uuid = UUID(uuidString: threadID) else { throw Failure.unsafe }
        let id = uuid.uuidString.lowercased()
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        let destination = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !Project.isSamePath(source, destination),
              try kind(source) == .typeDirectory, try kind(destination) == .typeDirectory else { throw Failure.unsafe }
        try withIdleWriter(id, in: source) {
            try withIdleWriter(id, in: destination) {
                let files = try matches(id, in: source)
                guard let original = files.first else { throw Failure.missing }
                guard files.count == 1 else { throw Failure.ambiguous }
                let old = try matches(id, in: destination)
                let name = original.lastPathComponent
                let date = name.dropFirst("rollout-".count).prefix(10).split(separator: "-")
                guard date.map(\.count) == [4, 2, 2], date.joined().allSatisfy({ $0.isASCII && $0.isNumber }) else {
                    throw Failure.unsafe
                }
                var folder = destination
                for component in archived ? ["archived_sessions"] : ["sessions"] + date.map(String.init) {
                    folder = folder.appending(path: component, directoryHint: .isDirectory)
                    if try kind(folder) == nil {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    }
                    guard try kind(folder) == .typeDirectory else { throw Failure.unsafe }
                }
                let target = folder.appending(path: name)
                let data = try Data(contentsOf: original, options: .mappedIfSafe)
                guard !data.isEmpty else { throw Failure.missing }
                try StateFile.write(data, to: target, isPrivate: true)
                for stale in old where !Project.isSamePath(stale, target) {
                    try FileManager.default.removeItem(at: stale)
                }
            }
        }
    }

    private static func matches(_ id: String, in home: URL) throws -> [URL] {
        var found: [URL] = []
        func visit(_ folder: URL, level: Int) throws {
            guard let type = try kind(folder) else { return }
            guard type == .typeDirectory else { throw Failure.unsafe }
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.nativePath) {
                if level < 3, name.count == (level == 0 ? 4 : 2), name.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    try visit(folder.appending(path: name), level: level + 1)
                } else if name.hasPrefix("rollout-"), name.hasSuffix("-\(id).jsonl") || name.hasSuffix("-\(id).jsonl.zst") {
                    let file = folder.appending(path: name)
                    guard try kind(file) == .typeRegular else { throw Failure.unsafe }
                    found.append(file)
                }
            }
        }
        try visit(home.appending(path: "sessions"), level: 0)
        try visit(home.appending(path: "archived_sessions"), level: 0)
        return found
    }

    private static func kind(_ path: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: path.nativePath)[.type] as? FileAttributeType
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
    }

    private static func withIdleWriter(_ id: String, in home: URL, perform: () throws -> Void) throws {
        let folder = home.appending(path: "thread-writer-locks")
        guard let type = try kind(folder) else { return try perform() }
        guard type == .typeDirectory else { throw Failure.unsafe }
        let file = folder.appending(path: "\(id).lock")
        guard let lock = try kind(file) else { return try perform() }
        guard lock == .typeRegular else { throw Failure.unsafe }
        #if os(Windows)
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw Failure.busy }
        defer { CloseHandle(handle) }
        #else
        let descriptor = open(file.nativePath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw Failure.busy }
        defer { close(descriptor) }
        let lockFile: @convention(c) (Int32, Int32) -> Int32 = flock
        guard lockFile(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        #endif
        try perform()
    }
}
