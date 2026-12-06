import Foundation

enum ClaudeHostNotice {
    private static let blockPattern = try! NSRegularExpression(
        pattern: #"<(system-reminder|side-sessions-event)>[\s\S]*?</\1>"#
    )

    static func stripped(_ text: String) -> String {
        guard text.contains("<system-reminder>") || text.contains("<side-sessions-event>") else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return blockPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isOnlyNotice(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != stripped(trimmed) && stripped(trimmed).isEmpty
    }
}
