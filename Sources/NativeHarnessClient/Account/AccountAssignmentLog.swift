import Foundation
import Observation

@MainActor @Observable
final class AccountAssignmentLog {
    static let capacity = 500
    static let fileName = "account-assignments.json"

    private(set) var assignments: [UUID: AccountAssignment] = [:]
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var isUnread = false

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        takeSaved()
        saveWhenReadable()
    }

    private func saveWhenReadable() {
        guard isUnread, let fileURL else { return }
        Task { [weak self] in
            while self?.isUnread == true {
                await StateFile.waitUntilReadable(fileURL)
                self?.save()
            }
        }
    }

    private func takeSaved() {
        guard let fileURL else { return }
        do {
            let saved = try StateFile.readUnlessHeld(fileURL) {
                try Self.decoder.decode([String: AccountAssignment].self, from: $0)
            } ?? [:]
            isUnread = false
            for (key, value) in saved {
                if let id = UUID(uuidString: key), assignments[id] == nil { assignments[id] = value }
            }
        } catch {
            isUnread = true
        }
    }

    func assignment(for taskID: UUID) -> AccountAssignment? { assignments[taskID] }

    func record(_ assignment: AccountAssignment, for taskID: UUID) {
        assignments[taskID] = assignment
        if assignments.count > Self.capacity {
            let oldest = assignments.sorted { $0.value.assignedAt < $1.value.assignedAt }
                .prefix(assignments.count - Self.capacity).map(\.key)
            for id in oldest { assignments[id] = nil }
        }
        save()
    }

    func remove(for taskID: UUID) {
        guard assignments.removeValue(forKey: taskID) != nil else { return }
        save()
    }

    private func save() {
        guard let fileURL else { return }
        if isUnread, !StateFile.isHeld(fileURL) { takeSaved() }
        guard !isUnread else { return }
        let values = Dictionary(uniqueKeysWithValues: assignments.map { ($0.key.uuidString, $0.value) })
        StateFileWriter.shared.write(fileURL) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try StateFile.write(encoder.encode(values), to: fileURL)
        }
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
