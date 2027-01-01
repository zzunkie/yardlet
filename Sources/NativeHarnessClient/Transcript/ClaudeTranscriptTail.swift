import Foundation

struct ClaudeTranscriptTail: Equatable, Sendable {
    static let initialBytes = 1 << 20
    static let stepBytes = 8 << 20
    static let placeBytes = 8 << 20
    static let leavingBytes = 16 << 20

    let providerSessionID: String
    var window: ClaudeTranscriptWindow?

    var bytes: Int { window?.bytes ?? Self.initialBytes }
    var hasEarlierHistory: Bool { window?.hasEarlierRecords ?? false }

    static func budget(after bytes: Int) -> Int {
        bytes < stepBytes ? min(bytes * 2, stepBytes) : bytes + stepBytes
    }
}

struct ClaudeTranscriptWindow: Equatable, Sendable {
    struct Record: Sendable {
        let offset: Int64
        let length: Int
        let parent: String?
        let logicalParent: String?
        let type: String?
        let isMeta: Bool
        let isSidechain: Bool
        let isCompaction: Bool
        let toolUses: [String]
        let toolResults: [String]
        let isOnlyToolResults: Bool
    }

    struct FileIdentity: Equatable, Sendable {
        let device: Int64
        let inode: UInt64
    }

    let sessionID: String
    let file: FileIdentity
    let end: Int64
    let bytes: Int
    let start: Int64
    let records: [String: Record]
    let seamRecord: String?
    let seamEntry: UUID?
    var partialRecord: String? = nil
    var partialEntry: UUID? = nil
    let hasEarlierRecords: Bool
    let version = UUID()

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.version == rhs.version }

    static func splicing(_ newest: [TranscriptEntry], into shown: [TranscriptEntry]) -> [TranscriptEntry]? {
        guard let firstTurn = newest.firstIndex(where: \.opensTurn),
              let index = shown.lastIndex(where: { $0.id == newest[firstTurn].id }) else { return nil }
        return Array(shown[..<index]) + newest[firstTurn...]
    }
}

struct ClaudeTranscriptRead: Sendable {
    var entries: [TranscriptEntry]
    var window: ClaudeTranscriptWindow
    var replacesThrough: UUID? = nil
    var contextUsage: ClaudeTranscriptContextUsage? = nil

    func applied(to shown: [TranscriptEntry]) -> [TranscriptEntry] {
        guard let replacesThrough else { return entries + shown }
        guard let index = shown.firstIndex(where: { $0.id == replacesThrough }) else { return shown }
        return entries + shown[(index + 1)...]
    }

    func replaces(_ bytes: Int, keeping places: [String]) -> Bool {
        guard window.bytes < bytes else { return false }
        guard !places.isEmpty else { return true }
        let kept = Set(entries.map(\.id.uuidString))
        return places.allSatisfy { kept.contains(ConversationTurnRows.turnID(ofPart: $0) ?? $0) }
    }
}
