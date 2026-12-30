import Foundation

struct ScheduleSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var schedules: [ScheduledTask] = []
}

@MainActor
protocol ScheduledTaskRepository {
    func load() throws -> ScheduleSnapshot?
    func save(_ snapshot: ScheduleSnapshot)
    func waitUntilReadable() async
    func settle() async
}

extension ScheduledTaskRepository {
    func waitUntilReadable() async {}
    func settle() async {}
}

@MainActor
final class InMemoryScheduledTaskRepository: ScheduledTaskRepository {
    var snapshot: ScheduleSnapshot?

    init(snapshot: ScheduleSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> ScheduleSnapshot? { snapshot }
    func save(_ snapshot: ScheduleSnapshot) { self.snapshot = snapshot }
}

struct FileScheduledTaskRepository: ScheduledTaskRepository {
    let fileURL: URL

    static func live(homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> FileScheduledTaskRepository {
        FileScheduledTaskRepository(
            fileURL: homeURL
                .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                .appending(path: "schedules.json")
        )
    }

    func load() throws -> ScheduleSnapshot? {
        struct Saved: Decodable {
            let version: Int
            let schedules: SavedEntries<ScheduledTask>
        }
        return try StateFile.readUnlessHeld(fileURL) { data in
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            guard saved.version == 1 else { throw CocoaError(.coderReadCorrupt) }
            return ScheduleSnapshot(schedules: StateFile.entries(saved.schedules, of: fileURL))
        }
    }

    func waitUntilReadable() async { await StateFile.waitUntilReadable(fileURL) }

    func settle() async { await StateFileWriter.shared.flushed() }

    func save(_ snapshot: ScheduleSnapshot) {
        StateFile.save(fileURL) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(snapshot)
        }
    }
}
