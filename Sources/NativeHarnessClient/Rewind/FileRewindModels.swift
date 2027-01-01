import Foundation

enum RewindFileState: Codable, Equatable, Hashable, Sendable {
    case absent
    case file(digest: String, size: Int64, executable: Bool)

    var digest: String? {
        if case let .file(digest, _, _) = self { return digest }
        return nil
    }
}

struct RewindFileStamp: Codable, Equatable, Hashable, Sendable {
    let size: Int64
    let modified: Double
    let executable: Bool
}

enum RewindSkipReason: String, Codable, Equatable, Sendable {
    case symbolicLink
    case outsideWorkspace
    case tooLargeNewFile
    case tooLargeFile
    case notAFile
    case unreadable
    case outOfReach
    case harnessUnsupported

    static var notRead: Self { PathRules.current.isWindows ? .outOfReach : .unreadable }

    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unreadable
    }
}

struct RewindSkippedFile: Codable, Equatable, Hashable, Sendable {
    let path: String
    let reason: RewindSkipReason
}

struct TurnFileChange: Codable, Equatable, Sendable {
    let path: String
    let before: RewindFileState
    let after: RewindFileState
}

enum TurnSnapshotIneligibility: String, Codable, Equatable, Error, Sendable {
    case notGitRepository
    case tooLarge
    case timedOut
    case changedDuringCapture
    case unfinished
    case failed
}

struct TurnSnapshotRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let taskID: UUID
    var messageID: String?
    let workspaceRoot: String
    let startedAt: Date
    var finishedAt: Date
    var lastUsedAt: Date
    var ineligibility: TurnSnapshotIneligibility?
    var overlappingTaskIDs: [UUID]
    var changes: [TurnFileChange]
    var skipped: [RewindSkippedFile]

    var isEligible: Bool { ineligibility == nil }
}

struct RewindReapplyEntry: Codable, Equatable, Sendable {
    let path: String
    let beforeRewind: RewindFileState
    let afterRewind: RewindFileState
}

struct RewindTurnChange: Codable, Equatable, Sendable {
    let turnID: UUID
    let change: TurnFileChange
}

struct RewindReapplyRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let taskID: UUID
    let workspaceRoot: String
    let createdAt: Date
    var lastUsedAt: Date
    let entries: [RewindReapplyEntry]
    var turnChanges: [RewindTurnChange]
}

struct RewindFingerprint: Codable, Equatable, Hashable, Sendable {
    let exists: Bool
    let isSymbolicLink: Bool
    let isRegularFile: Bool
    let size: Int64
    let digest: String?
    let executable: Bool

    var isUnreadable: Bool { exists && isRegularFile && digest == nil }

    static let missing = RewindFingerprint(exists: false, isSymbolicLink: false, isRegularFile: false, size: 0, digest: nil,
                                           executable: false)

    func matches(_ state: RewindFileState) -> Bool {
        switch state {
        case .absent: !exists
        case let .file(digest, size, executable):
            isRegularFile && !isSymbolicLink && self.size == size && self.digest == digest
                && (PathRules.current.isWindows || self.executable == executable)
        }
    }
}

enum RewindFileAction: String, Codable, Equatable, Sendable {
    case restore
    case recreate
    case remove
}

enum RewindUnselectedReason: String, Codable, Equatable, Sendable {
    case changedAfterward
    case anotherTaskRanAlongside
}

struct TurnRewindFile: Equatable, Identifiable, Sendable {
    let path: String
    let action: RewindFileAction
    let target: RewindFileState
    let fingerprint: RewindFingerprint
    let isSelectedByDefault: Bool
    let unselectedReason: RewindUnselectedReason?

    var id: String { path }
}

enum TurnRewindKind: Equatable, Sendable {
    case rewind(turnIDs: [UUID])
    case reapply(recordID: UUID)
}

enum FileRewindRoute: Equatable, Sendable {
    case harness
    case snapshot

    var supportsFileSelection: Bool { self == .snapshot }
}

struct TurnRewindPreview: Equatable, Identifiable, Sendable {
    let id: UUID
    let taskID: UUID
    let kind: TurnRewindKind
    let workspaceRoot: URL
    let files: [TurnRewindFile]
    let skipped: [RewindSkippedFile]
    let route: FileRewindRoute

    var supportsFileSelection: Bool { route.supportsFileSelection }
    var defaultSelection: Set<String> { Set(files.filter(\.isSelectedByDefault).map(\.path)) }
}

struct FileRewindOutcome: Equatable, Sendable {
    let reapplyRecordID: UUID?
    let paths: [String]
    let notice: FileRewindNotice
}

enum FileRewindError: Error, Equatable, LocalizedError {
    case unavailable
    case unknownPreview
    case nothingSelected
    case changedSincePreview([String])
    case unsafePath(String)
    case writeFailed(String, stillChanged: [String] = [])
    case recordNotSaved

    var errorDescription: String? {
        switch self {
        case .changedSincePreview: L10n.string("The file changes have changed. Review them again.")
        case .unknownPreview, .nothingSelected: L10n.string("Review the file changes before restoring them.")
        case .recordNotSaved:
            L10n.string("Nothing was changed: Yardlet couldn't save what it needs to put the files back again.")
        case let .writeFailed(path, left) where !left.isEmpty:
            L10n.format("“%@” couldn't be changed. These files had already been changed and couldn't be put back: %@.", path, Self.names(left))
        case let .writeFailed(path, _) where PathRules.current.isWindows:
            L10n.format("“%@” couldn't be changed, so nothing was changed. Close the program that uses it, then try again.", path)
        case let .writeFailed(path, _): L10n.format("“%@” couldn't be changed, so nothing was changed.", path)
        case .unavailable, .unsafePath: L10n.string("File restore is unavailable.")
        }
    }

    private static func names(_ paths: [String]) -> String {
        paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? ", …" : "")
    }
}
