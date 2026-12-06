import Foundation

@MainActor
enum ConversationBlankViewportLog {
    static let defaultsKey = "Yardlet.debug.blankViewportLog"

    static var isEnabled: Bool = UserDefaults.yardlet.bool(forKey: defaultsKey)

    static var write: (String) -> Void = { line in appendToFile(line) }

    static var liveFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/Yardlet", directoryHint: .isDirectory)
            .appending(path: "blank-frames.log")
    }

    static var fileURL: URL = isTestProcess
        ? FileManager.default.temporaryDirectory
            .appending(path: "yardlet-test-logs-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            .appending(path: "blank-frames.log")
        : liveFileURL

    static let isTestProcess = NSClassFromString("XCTestCase") != nil

    private static let queue = DispatchQueue(label: "Yardlet.blankViewportLog", qos: .utility)

    static func flush() {
        queue.sync {}
    }

    static func appendToFile(_ line: String) {
        let url = fileURL
        let text = "\(Date().formatted(.iso8601)) \(line)\n"
        queue.async {
            let manager = FileManager.default
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path(percentEncoded: false)) {
                manager.createFile(atPath: url.path(percentEncoded: false), contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }
}

@MainActor
final class ConversationBlankViewportMonitor {
    var conversationID = "-"
    private var lastAction = "opened"
    private var metrics: TranscriptScrollMetrics?
    private var isFollowing = true
    private var itemCount = 0
    private var visibleCount: Int?
    private var blankSince: Date?

    func note(_ action: String) {
        lastAction = action
    }

    func observe(itemCount: Int) {
        self.itemCount = itemCount
        evaluate()
    }

    func observe(_ metrics: TranscriptScrollMetrics, isFollowing: Bool) {
        self.metrics = metrics
        self.isFollowing = isFollowing
        evaluate()
    }

    func observe(visibleItems: Int) {
        visibleCount = visibleItems
        evaluate()
    }

    private var isBlank: Bool {
        guard itemCount > 0, let metrics, metrics.viewport.width >= 80, metrics.viewport.height >= 60 else {
            return false
        }
        let pastContent = metrics.offset >= metrics.height - 1 || metrics.offset + metrics.viewport.height <= 1
        return pastContent || visibleCount == 0
    }

    static let threshold: Duration = .milliseconds(50)
    private var pending: Task<Void, Never>?
    private var isLogged = false

    private func evaluate() {
        let blank = isBlank
        if blank, blankSince == nil {
            blankSince = Date()
            let began = describe()
            pending = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.threshold)
                guard let self, !Task.isCancelled, self.blankSince != nil else { return }
                self.isLogged = true
                ConversationBlankViewportLog.write("blank viewport began: \(began); still blank: \(self.describe())")
            }
        } else if !blank, let since = blankSince {
            blankSince = nil
            pending?.cancel()
            pending = nil
            guard isLogged else { return }
            isLogged = false
            let elapsed = Int(Date().timeIntervalSince(since) * 1000)
            ConversationBlankViewportLog.write("blank viewport ended after \(elapsed) ms: \(describe())")
        }
    }

    private func describe() -> String {
        let geometry = metrics.map {
            String(format: "offset %.0f, viewport %.0fx%.0f, content %.0f, from end %.0f",
                   $0.offset, $0.viewport.width, $0.viewport.height, $0.height, $0.distance)
        } ?? "no geometry"
        return "task \(conversationID), turns \(itemCount), visible \(visibleCount.map(String.init) ?? "?"), "
            + "\(geometry), following \(isFollowing), last \(lastAction)"
    }
}
