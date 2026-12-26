import Foundation

struct TerminalSpeech {
    static let longest = 40

    private var next: Int?

    var isFollowing: Bool { next != nil }

    mutating func entered(at row: Int) { next = row + 1 }

    mutating func stop() { next = nil }

    mutating func rows(upTo cursor: Int, isBlank: Bool) -> ClosedRange<Int>? {
        guard let start = next, cursor != start - 1 else { return nil }
        next = isBlank ? cursor : cursor + 1
        return max(min(start, cursor), cursor - Self.longest + 1)...cursor
    }

    static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
