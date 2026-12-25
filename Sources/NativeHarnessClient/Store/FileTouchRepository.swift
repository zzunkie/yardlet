import Foundation

struct FileTouchRepository: Sendable {
    let directoryURL: URL

    init(directoryURL: URL) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    func load(for taskID: UUID) -> FileTouches? {
        guard let data = try? StateFile.data(fileURL(for: taskID)) else { return nil }
        return try? JSONDecoder().decode(FileTouches.self, from: data)
    }

    func save(_ touches: FileTouches, for taskID: UUID) {
        guard let data = try? JSONEncoder().encode(touches) else { return }
        try? StateFile.write(data, to: fileURL(for: taskID))
    }

    func remove(for taskID: UUID) {
        try? StateFile.remove(fileURL(for: taskID))
    }

    private func fileURL(for taskID: UUID) -> URL {
        directoryURL.appending(path: "\(taskID.uuidString).json")
    }
}
