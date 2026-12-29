import Foundation

enum BotLimits {
    static let exchangesWithoutPerson = 6
    static let sendUndoSeconds: TimeInterval = 5
    static let memoryTokenBudget = 3_000
    static let cleanupReadCharacters = 40_000
    static let cleanupNewLinesPerDay = 6
    static let quietHoursBeforeCleanup: TimeInterval = 4 * 3_600
    static let failuresBeforePause = 3
}

struct BotSourceRef: Equatable, Hashable, Sendable {
    var taskID: String
    var position: Int?
}

enum BotMemoryScope: String, Equatable, Sendable { case aboutMe, currentState }

enum BotMemoryProvenance: String, Equatable, Sendable { case person, botInference, external }

enum BotMemoryStatus: String, Equatable, Sendable { case active, pendingConfirmation, forgotten }

struct BotMemory: Equatable, Sendable, Identifiable {
    var id: String
    var scope: BotMemoryScope
    var workspaceID: String
    var botID: String?
    var originBotID: String?
    var text: String
    var normalizedKey: String
    var provenance: BotMemoryProvenance
    var createdAt: Date
    var updatedAt: Date
    var source: BotSourceRef?
    var status: BotMemoryStatus
    var revision: Int
}

enum BotMemoryText {
    static func normalizedKey(_ text: String) -> String {
        let folded = text.precomposedStringWithCanonicalMapping.lowercased()
        let words = folded.unicodeScalars.split { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
        }
        return words.map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
    }
}

enum BotPromiseStatus: String, Equatable, Sendable { case open, completed, paused, cancelled }

struct BotPromise: Equatable, Sendable, Identifiable {
    var id: String
    var botID: String
    var title: String
    var task: String
    var whenSpec: String
    var scheduledTaskID: String?
    var source: BotSourceRef?
    var status: BotPromiseStatus = .open
    var consecutiveFailures = 0
    var createdAt: Date
    var updatedAt: Date
    var lastFiredAt: Date?
    var lastOutcome: String?
    var revision = 0
}

struct BotActivity: Equatable, Sendable, Identifiable {
    var id: String
    var botID: String
    var timestamp: Date
    var kind: String
    var summary: String
    var targetRef: String?
    var idempotencyKey: String?
    var source: BotSourceRef?
}

struct BotSessionLink: Equatable, Sendable {
    var botID: String
    var taskID: String
    var harnessID: String
    var accountID: String?
    var sessionID: String?
    var lastDeliveredDefinitionRevision: Int?
    var lastDeliveredMemoryRevision: Int?
    var lastDeliveredPromiseRevision: Int? = nil
    var needsFullDelivery = true
    var retiredAt: Date? = nil
    var updatedAt: Date

    var isCurrent: Bool { retiredAt == nil }
}

struct BotDefinitionRevision: Equatable, Sendable, Identifiable {
    var id: Int
    var botID: String
    var createdAt: Date
    var summary: String
    var snapshot: BotDefinitionSnapshot
}

struct BotStateCounts: Equatable, Sendable {
    var currentStateMemories = 0
    var sharedMemoriesFromBot = 0
    var promises = 0
    var activity = 0
    var sessionLinks = 0
    var definitionRevisions = 0
}
