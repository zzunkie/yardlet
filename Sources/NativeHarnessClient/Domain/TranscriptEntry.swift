import Foundation

enum TranscriptActivityState: String, Codable, Equatable, Sendable {
    case running
    case completed
    case failed
    case stopped
}

enum TranscriptPermissionState: String, Codable, Equatable, Sendable {
    case pending
    case allowed
    case denied
    case expired
}

struct TranscriptImageAttachment: Codable, Equatable, Sendable {
    let url: URL?
    let name: String?

    init(url: URL?, name: String?) {
        self.url = url
        self.name = name
    }

    init(url: URL) {
        self.url = url
        name = url.scheme == "data" || ComposerAttachmentIntake.isPastedImage(url)
            ? nil : (url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent)
    }

    private enum CodingKeys: String, CodingKey { case url, name }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let url, url.scheme != "data" { try container.encode(url, forKey: .url) }
        try container.encodeIfPresent(name, forKey: .name)
    }
}

enum TranscriptEntryContent: Codable, Equatable, Sendable {
    case user(text: String, images: [TranscriptImageAttachment]? = nil)
    case assistant(text: String, isStreaming: Bool)
    case reasoning(text: String, isStreaming: Bool)
    case activity(HarnessActivity, state: TranscriptActivityState)
    case permission(PermissionRequest, state: TranscriptPermissionState)
    case plan(String)
    case error(message: String, recoverable: Bool, transient: Bool? = nil)
    case compaction(HarnessContextCompaction)
    case usageLimit(HarnessRateLimit)
}

enum TranscriptRequestOrigin: String, Codable, Equatable, Sendable {
    case scheduled
    case provider
}

struct TranscriptEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    var content: TranscriptEntryContent
    var joinsRunningTurn: Bool?
    var origin: TranscriptRequestOrigin?
    var isProgressUpdate: Bool?
    var turnStoppedAt: Date?
    var isUnsent: Bool?

    static let unrecordedTime = Date(timeIntervalSince1970: 0)

    var recordedAt: Date? {
        createdAt > Self.unrecordedTime ? createdAt : nil
    }

    func made(at date: Date) -> TranscriptEntry {
        TranscriptEntry(id: id, createdAt: date, content: content, joinsRunningTurn: joinsRunningTurn, origin: origin,
                        isProgressUpdate: isProgressUpdate, turnStoppedAt: turnStoppedAt, isUnsent: isUnsent)
    }

    var pendingPermission: PermissionRequest? {
        if case let .permission(request, .pending) = content { return request }
        return nil
    }

    var activityID: String? {
        if case let .activity(activity, _) = content { return activity.id }
        return nil
    }

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        content: TranscriptEntryContent,
        joinsRunningTurn: Bool? = nil,
        origin: TranscriptRequestOrigin? = nil,
        isProgressUpdate: Bool? = nil,
        turnStoppedAt: Date? = nil,
        isUnsent: Bool? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.content = content
        self.joinsRunningTurn = joinsRunningTurn
        self.origin = origin
        self.isProgressUpdate = isProgressUpdate
        self.turnStoppedAt = turnStoppedAt
        self.isUnsent = isUnsent
    }
}
