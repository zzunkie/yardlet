import Foundation

struct TaskStorageLocation: Codable, Hashable, Sendable {
    var scope: SessionEnvironmentScope
    var connection: ProviderConnection?
    var runtimeExecutablePath: String
    var workspacePath: String

    init(scope: SessionEnvironmentScope, connection: ProviderConnection?, runtimeExecutableURL: URL, workspaceURL: URL) {
        self.scope = scope
        self.connection = connection
        runtimeExecutablePath = runtimeExecutableURL.standardizedFileURL.nativePath
        workspacePath = workspaceURL.standardizedFileURL.nativePath
    }

    init(of record: SessionRecord) {
        self.init(scope: record.environmentScope, connection: record.connection,
                  runtimeExecutableURL: record.runtimeExecutableURL, workspaceURL: record.workspaceURL)
    }

    var runtimeExecutableURL: URL { URL(filePath: runtimeExecutablePath) }
}

struct TaskArchiveBoundary: Codable, Hashable, Sendable {
    var sequence: Int64
    var itemKey: String?

    static let start = TaskArchiveBoundary(sequence: 0, itemKey: nil)
}

struct TaskHandoffRange: Codable, Hashable, Sendable {
    var start: TaskArchiveBoundary
    var end: TaskArchiveBoundary?
    var startedAt: Date
    var endedAt: Date?
    var handoff: String?

    func contains(_ date: Date) -> Bool {
        date >= startedAt && endedAt.map { date <= $0 } ?? true
    }

    func allowsChange(ofTurnAt date: Date?, inWholeSeconds: Bool) -> Bool {
        guard let date, date != TranscriptEntry.unrecordedTime else { return false }
        if contains(date) { return true }
        guard inWholeSeconds, endedAt.map({ date <= $0 }) ?? true else { return false }
        return date >= Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.down))
    }

    func holds(_ sequence: Int64) -> Bool {
        sequence > start.sequence && end.map { sequence <= $0.sequence } ?? true
    }
}

struct TaskSessionEntry: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let harness: HarnessKind
    var device: String
    var providerSessionID: String?
    var storage: TaskStorageLocation
    let order: Int
    var providerOptions: [String: String]
    var ranges: [TaskHandoffRange]
    let createdAt: Date
    var lastUsedAt: Date
    var carriedStage: String?
    var sessionGone: Bool?

    var account: String? { storage.connection?.id }

    var lastBoundary: TaskArchiveBoundary? { ranges.last?.end }

    var ownRanges: [TaskHandoffRange] {
        guard order == 0, !ranges.isEmpty else { return ranges }
        var ranges = ranges
        ranges[0].startedAt = .distantPast
        return ranges
    }
}

struct TaskSessionChain: Codable, Hashable, Sendable {
    var entries: [TaskSessionEntry]
    var activeEntryID: UUID
    var pending: PendingHarnessSwitch?

    static let thisDevice = "local"

    var activeEntry: TaskSessionEntry? { entries.first { $0.id == activeEntryID } }

    func entry(_ id: UUID) -> TaskSessionEntry? { entries.first { $0.id == id } }

    var spansHarnesses: Bool { Set(entries.map(\.harness)).count > 1 }

    static func starting(from record: SessionRecord, device: String, at date: Date) -> TaskSessionChain {
        let entry = TaskSessionEntry(
            id: UUID(), harness: record.harness, device: device, providerSessionID: record.providerSessionID,
            storage: TaskStorageLocation(of: record), order: 0, providerOptions: record.providerOptions,
            ranges: [TaskHandoffRange(start: .start, end: nil, startedAt: record.createdAt, endedAt: nil)],
            createdAt: record.createdAt, lastUsedAt: max(record.updatedAt, date))
        return TaskSessionChain(entries: [entry], activeEntryID: entry.id, pending: nil)
    }

    var entryInUse: TaskSessionEntry? {
        pending.flatMap { entry($0.targetEntryID) } ?? activeEntry
    }

    func isSinceLastSwitch(_ date: Date) -> Bool {
        guard spansHarnesses, let range = entryInUse?.ranges.last else { return true }
        return date >= range.startedAt
    }

    func reconciled(with record: SessionRecord, device: String, at date: Date) -> TaskSessionChain {
        var chain = self
        guard let index = chain.entries.firstIndex(where: { $0.id == (chain.entryInUse?.id ?? activeEntryID) })
        else { return .starting(from: record, device: device, at: date) }
        guard chain.entries[index].harness == record.harness else {
            chain.pending = nil
            if let match = chain.entries.lastIndex(where: {
                $0.harness == record.harness && $0.providerSessionID == record.providerSessionID
            }) {
                chain.activeEntryID = chain.entries[match].id
                chain.entries[match].storage = TaskStorageLocation(of: record)
                return chain
            }
            return chain.adding(record, device: device, at: date)
        }
        if chain.entries[index].providerSessionID != record.providerSessionID {
            chain.entries[index].providerSessionID = record.providerSessionID
        }
        let storage = TaskStorageLocation(of: record)
        if chain.entries[index].storage != storage { chain.entries[index].storage = storage }
        if chain.entries[index].providerOptions != record.providerOptions {
            chain.entries[index].providerOptions = record.providerOptions
        }
        return chain
    }

    private func adding(_ record: SessionRecord, device: String, at date: Date) -> TaskSessionChain {
        var chain = self
        let entry = TaskSessionEntry(
            id: UUID(), harness: record.harness, device: device, providerSessionID: record.providerSessionID,
            storage: TaskStorageLocation(of: record), order: (entries.map(\.order).max() ?? -1) + 1,
            providerOptions: record.providerOptions,
            ranges: [TaskHandoffRange(start: .start, end: nil, startedAt: date, endedAt: nil)],
            createdAt: date, lastUsedAt: date)
        chain.entries.append(entry)
        chain.activeEntryID = entry.id
        return chain
    }
}

extension SessionRecord {
    mutating func use(_ entry: TaskSessionEntry) {
        replaceHarness(with: entry.harness, scope: entry.storage.scope)
        providerSessionID = entry.providerSessionID
        connection = entry.storage.connection
        runtimeExecutableURL = entry.storage.runtimeExecutableURL.standardizedFileURL
        providerOptions = entry.providerOptions
    }
}
