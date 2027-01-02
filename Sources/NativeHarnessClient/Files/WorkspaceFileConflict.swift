import Foundation

enum WorkspaceFileSaveStatus: Equatable, Sendable {
    case idle
    case edited
    case saving
    case saved
    case paused
}

struct WorkspaceFileConflict: Equatable, Sendable {
    let path: String
    let baseText: String
    let mineText: String
    let diskText: String?
    let diskDigest: String?
    let encoding: WorkspaceFileEncoding
    let merge: FileThreeWayMergeResult?
    var choices: [Int: FileMergeChoice]
    let autoMergedCount: Int
    var authorName: String?
    var authorHarness: HarnessKind?

    var isMissingOnDisk: Bool { diskText == nil }

    static func overlapping(
        path: String,
        baseText: String,
        mineText: String,
        diskText: String,
        diskDigest: String,
        encoding: WorkspaceFileEncoding,
        merge: FileThreeWayMergeResult,
        existingChoices: [Int: FileMergeChoice] = [:],
        authorName: String? = nil,
        authorHarness: HarnessKind? = nil
    ) -> Self {
        var choices: [Int: FileMergeChoice] = [:]
        for item in merge.conflicts {
            choices[item.id] = existingChoices[item.id] ?? .mine
        }
        return Self(
            path: path,
            baseText: baseText,
            mineText: mineText,
            diskText: diskText,
            diskDigest: diskDigest,
            encoding: encoding,
            merge: merge,
            choices: choices,
            autoMergedCount: merge.autoMergedCount,
            authorName: authorName,
            authorHarness: authorHarness
        )
    }

    static func missing(
        path: String,
        baseText: String,
        mineText: String,
        encoding: WorkspaceFileEncoding,
        authorName: String? = nil,
        authorHarness: HarnessKind? = nil
    ) -> Self {
        Self(
            path: path,
            baseText: baseText,
            mineText: mineText,
            diskText: nil,
            diskDigest: nil,
            encoding: encoding,
            merge: nil,
            choices: [0: .mine],
            autoMergedCount: 0,
            authorName: authorName,
            authorHarness: authorHarness
        )
    }

    func resolvedText() -> String {
        if let merge {
            return merge.resolvedText(choices: choices)
        }
        return mineText
    }
}
