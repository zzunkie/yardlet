import Foundation

struct ClaudeBashMessage: Equatable, Sendable {
    let command: String
    let output: String
    let hasOutput: Bool

    static let outputCharacterLimit = 102_400
    static let truncationMarker = "[output truncated]\n"

    static func text(command: String, stdout: String, stderr: String = "") -> String {
        "<bash-input>\(neutralizingMentions(command))</bash-input>"
            + "<bash-stdout>\(escaped(neutralizingMentions(stdout)))</bash-stdout>"
            + "<bash-stderr>\(escaped(neutralizingMentions(stderr)))</bash-stderr>"
    }

    static func inputText(command: String) -> String {
        "<bash-input>\(neutralizingMentions(command))</bash-input>"
    }

    static func capped(_ output: String) -> String {
        guard output.count > outputCharacterLimit else { return output }
        return truncationMarker + String(output.suffix(outputCharacterLimit))
    }

    static func parse(_ text: String) -> ClaudeBashMessage? {
        guard text.contains("<bash-input>"), let parts = tags(in: text), let input = parts["bash-input"] else { return nil }
        let unescapes = parts["bash-stdout"] != nil
        let decode: (String) -> String = { unescapes ? ClaudeLocalCommand.unescapedOutput($0) : $0 }
        let stdout = parts["bash-stdout"].map { decode(strippingEscapeSequences($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let stderr = parts["bash-stderr"].map { decode(strippingEscapeSequences($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let output = [stdout, stderr].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        return ClaudeBashMessage(
            command: decode(input.trimmingCharacters(in: .whitespacesAndNewlines)),
            output: output,
            hasOutput: stdout != nil || stderr != nil
        )
    }

    static func joining(input: String, output: String) -> String? {
        guard let command = parse(input), !command.hasOutput,
              !output.contains("<bash-input>"), let parts = tags(in: output),
              parts["bash-stdout"] != nil || parts["bash-stderr"] != nil else { return nil }
        return "<bash-input>\(escaped(command.command))</bash-input>"
            + "<bash-stdout>\(escaped(parts["bash-stdout"] ?? ""))</bash-stdout>"
            + "<bash-stderr>\(escaped(parts["bash-stderr"] ?? ""))</bash-stderr>"
    }

    static func isOutputOnly(_ text: String) -> Bool {
        guard !text.contains("<bash-input>"), text.contains("<bash-std"), let parts = tags(in: text) else { return false }
        return parts["bash-stdout"] != nil || parts["bash-stderr"] != nil
    }

    static func summary(of text: String) -> String? {
        parse(text).map { "! \($0.command)" }
    }

    static func readableText(of text: String) -> String? {
        parse(text).map { message in
            (["! \(message.command)"] + (message.output.isEmpty ? [] : [message.output])).joined(separator: "\n")
        }
    }

    private static let tagPattern = try! NSRegularExpression(
        pattern: #"<(bash-input|bash-stdout|bash-stderr)>([\s\S]*?)</\1>"#
    )
    private static let foreignTagPattern = try! NSRegularExpression(
        pattern: #"<(command-name|command-message|command-args|local-command-stdout|local-command-stderr)>"#
    )

    private static func tags(in text: String) -> [String: String]? {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        guard foreignTagPattern.firstMatch(in: text, range: whole) == nil else { return nil }
        var parts: [String: String] = [:]
        var rest = ""
        var cursor = 0
        for match in tagPattern.matches(in: text, range: whole) {
            let name = source.substring(with: match.range(at: 1))
            guard parts[name] == nil else { continue }
            parts[name] = source.substring(with: match.range(at: 2))
            rest += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
        }
        rest += source.substring(from: cursor)
        guard !parts.isEmpty, rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return parts
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let escapeSequencePattern = try! NSRegularExpression(
        pattern: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])"#
    )

    private static func strippingEscapeSequences(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return escapeSequencePattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: ""
        )
    }

    static func neutralizingMentions(_ text: String) -> String {
        guard text.contains("@") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            guard scalar == "@" else { result.append(scalar); continue }
            var next = index + 1
            while next < scalars.count, ["\u{FEFF}", "\u{0B}", "\u{0C}"].contains(scalars[next]) { next += 1 }
            guard next < scalars.count, !scalars[next].properties.isWhitespace else { result.append(scalar); continue }
            var previous = index - 1
            while previous >= 0, scalars[previous].properties.generalCategory == .format { previous -= 1 }
            let startsWord = previous < 0 || scalars[previous].properties.isWhitespace
                || ["\u{85}", "\u{3002}", "\u{3001}", "\u{FF1F}", "\u{FF01}"].contains(scalars[previous])
            result.append(startsWord ? "\u{FF20}" : scalar)
        }
        return String(result)
    }
}
