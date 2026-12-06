import Foundation

struct FileTouchRepository: Sendable {
    let directoryURL: URL

    init(directoryURL: URL) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    func load(for taskID: UUID) -> FileTouches? {
        guard let data = try? Data(contentsOf: fileURL(for: taskID)) else { return nil }
        return try? JSONDecoder().decode(FileTouches.self, from: data)
    }

    func save(_ touches: FileTouches, for taskID: UUID) {
        guard let data = try? JSONEncoder().encode(touches) else { return }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: taskID), options: .atomic)
        } catch {
        }
    }

    func remove(for taskID: UUID) {
        let url = fileURL(for: taskID)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func fileURL(for taskID: UUID) -> URL {
        directoryURL.appending(path: "\(taskID.uuidString).json")
    }
}
