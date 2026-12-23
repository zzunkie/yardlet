import Foundation

enum PrivateFeedbackErrorSummary {
    private static let emailLocal = #"[\p{L}\p{N}.!#$%&'*+/=?^_`{|}~-]"#
    private static let rules: [(NSRegularExpression, String)] = [
        (#"\x1B\[[0-?]*[ -/]*[@-~]|[[\p{Cc}\p{Cf}]&&[^\s]]"#, ""),
        (#"(?i)\b[a-z][a-z0-9+.-]{0,31}://[^\s"'<>]+"#, "<url>"),
        (#"\?[^?\s"'<>]*=[^\s"'<>]*"#, "<query>"),
        (#"(["'`])(?:~?[/\\]|[a-zA-Z]:[/\\])[^\r\n]*?\1"#, "<path>"),
        (#"(?<![\w/])(?:~?/|[a-zA-Z]:[/\\]|\\\\)[^\r\n]*"#, "<path>"),
        (#"(?:"[^"\r\n]+"|(?<!\#(emailLocal))\#(emailLocal)+)@[\p{L}\p{N}.-]+"#, "<email>"),
        (#"(?i)\b(?:bearer|basic)\s+[^\s"'<>;,]+"#, "<credential>"),
        (#"(?i)\b(?:sk-|gh[pousr]_|github_pat_|xox[a-z.]*-)[a-z0-9_.-]+"#, "<credential>"),
        (#"\beyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*"#, "<credential>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func redact(_ message: String) -> String? {
        var text = message
        if let start = text.firstIndex(of: "{"),
           let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text[start...].utf8)) {
            let detail = value["error"]?["message"]?.stringValue ?? value["message"]?.stringValue
            text = String(text[..<start]) + (detail ?? "")
        }
        for (pattern, replacement) in rules {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                    withTemplate: replacement)
        }
        text = CredentialText.scrub(text)
            .components(separatedBy: CharacterSet.controlCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > 300 ? String(text.prefix(299)) + "…" : text
    }
}
