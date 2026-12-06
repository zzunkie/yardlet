import Foundation

struct ClaudeTaskNotification: Equatable, Sendable {
    let summary: String
    let status: String?

    static let tag = "task-notification"

    static func parse(_ text: String) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<\(tag)>"), trimmed.hasSuffix("</\(tag)>") else { return nil }
        let status = element("status", in: trimmed)
        guard let summary = element("summary", in: trimmed) ?? status else { return nil }
        return Self(summary: summary, status: status)
    }

    private static func element(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        let value = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
