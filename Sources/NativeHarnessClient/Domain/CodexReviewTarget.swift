import Foundation

enum CodexReviewTarget: Codable, Equatable, Sendable {
    case uncommittedChanges
    case baseBranch(String)

    var jsonValue: JSONValue {
        switch self {
        case .uncommittedChanges: .object(["type": .string("uncommittedChanges")])
        case let .baseBranch(branch): .object(["type": .string("baseBranch"), "branch": .string(branch)])
        }
    }
}

struct CodexReviewRequest: Identifiable {
    let id = UUID()
    let session: SessionRecord
    let draft: TaskDraftSnapshot?
}
