import Foundation

public enum MobileApproval {
    public struct Answer: Equatable, Sendable {
        public var id: String
        public var title: String
        public var role: String

        public init(id: String, title: String, role: String) {
            self.id = id
            self.title = title
            self.role = role
        }
    }

    public struct Layout: Equatable, Sendable {
        public var deny: Answer?
        public var more: [Answer]
        public var lead: Answer?
    }

    public static func layout(_ answers: [Answer]) -> Layout {
        let lead = answers.first { $0.role == "primary" } ?? answers.first { $0.role != "destructive" }
        let deny = answers.first { $0.role == "destructive" }
        let more = answers.filter { $0.id != lead?.id && $0.id != deny?.id }.reversed()
        return Layout(deny: deny, more: Array(more), lead: lead)
    }

    public static func legacyAnswers(options: [String], titles: [String: String]?,
                                     defaultTitles: [String: String]) -> [Answer] {
        [("deny", "destructive"), ("allowForSession", "secondary"), ("allowOnce", "primary")]
            .filter { options.contains($0.0) }
            .map { Answer(id: $0.0, title: titles?[$0.0] ?? defaultTitles[$0.0] ?? $0.0, role: $0.1) }
    }

    public static func split(_ title: String) -> (answer: String, note: String?) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(")"), let open = trimmed.range(of: " (", options: .backwards) else {
            return (title, nil)
        }
        let answer = trimmed[..<open.lowerBound].trimmingCharacters(in: .whitespaces)
        let note = trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)].trimmingCharacters(in: .whitespaces)
        guard !answer.isEmpty, !note.isEmpty else { return (title, nil) }
        return (answer, note)
    }
}
