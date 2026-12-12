import Foundation
import Observation

@MainActor
@Observable
final class CodexQuestionSkips {
    static let shared = CodexQuestionSkips()

    private(set) var itemIDs: Set<String> = []

    func skip(_ questions: [CodexAsyncQuestion]) {
        itemIDs.formUnion(questions.map(\.itemID))
    }

    func unskipped(_ questions: [CodexAsyncQuestion]) -> [CodexAsyncQuestion] {
        itemIDs.isEmpty ? questions : questions.filter { !itemIDs.contains($0.itemID) }
    }
}
