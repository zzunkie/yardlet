import Foundation

enum TemporaryItem {
    private static let pauses: [Duration] = [.milliseconds(100), .milliseconds(400), .seconds(2), .seconds(10), .seconds(30)]

    static func makeForOutput(_ file: URL) throws -> FileHandle {
        #if os(Windows)
        return try WindowsFileOpening.makeForOutput(file)
        #else
        FileManager.default.createFile(atPath: file.path, contents: nil)
        return try FileHandle(forWritingTo: file)
        #endif
    }

    static func remove(_ item: URL) {
        guard !isGone(item) else { return }
        Task.detached(priority: .utility) {
            for pause in pauses {
                try? await Task.sleep(for: pause)
                if isGone(item) { return }
            }
        }
    }

    private static func isGone(_ item: URL) -> Bool {
        if (try? FileManager.default.removeItem(at: item)) != nil { return true }
        return !FileManager.default.fileExists(atPath: item.nativePath)
    }
}
