import Foundation
import Observation

@MainActor
@Observable
final class CodexUnsentReplies {
    static let shared = CodexUnsentReplies()

    private(set) var replies: Set<String> = []

    func add(_ reply: String) { replies.insert(reply) }

    func remove(_ reply: String) {
        if replies.contains(reply) { replies.remove(reply) }
    }
}
