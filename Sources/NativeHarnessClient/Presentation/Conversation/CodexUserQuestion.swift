import Foundation

struct CodexUserQuestion: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let label: String
        let detail: String?
    }

    let heading: String
    let hint: String?
    let options: [Option]
    let recommendedIndex: Int?

    init(heading: String, hint: String? = nil, options: [Option] = [], recommendedIndex: Int? = nil) {
        self.heading = heading
        self.hint = hint
        self.options = options
        self.recommendedIndex = recommendedIndex.flatMap { options.indices.contains($0) ? $0 : nil }
    }

    init?(body: String, attributes: [String: String]) {
        var heading: String?
        var hint: [String] = []
        var options: [(label: String, detail: [String])] = []
        for raw in body.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let item = Self.optionText(line) {
                let (label, rest) = Self.label(item)
                options.append((label, rest.map { [$0] } ?? []))
            } else if !options.isEmpty {
                options[options.count - 1].detail.append(Self.unwrapped(trimmed))
            } else if heading == nil {
                heading = Self.headingText(trimmed)
            } else {
                hint.append(trimmed)
            }
        }
        let shownHeading = heading ?? ""
        let shownHint = hint.isEmpty ? nil : hint.joined(separator: "\n")
        guard !shownHeading.isEmpty || shownHint != nil || !options.isEmpty else { return nil }
        let recommended = attributes["recommend"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        self.init(
            heading: shownHeading, hint: shownHint,
            options: options.map { Option(label: $0.label, detail: $0.detail.isEmpty ? nil : $0.detail.joined(separator: " ")) },
            recommendedIndex: recommended.map { $0 - 1 }
        )
    }

    var copyText: String {
        var parts = [heading]
        if let hint { parts.append(hint) }
        if !options.isEmpty {
            parts.append(options.enumerated().map { number, option in
                "\(number + 1). \(option.label)" + (option.detail.map { "\n   \($0)" } ?? "")
            }.joined(separator: "\n"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func reply(_ answers: [(question: CodexUserQuestion, answer: String)]) -> String? {
        let answered = answers.compactMap { pair -> (String, String)? in
            let answer = pair.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return answer.isEmpty ? nil : (pair.question.heading, answer)
        }
        guard !answered.isEmpty else { return nil }
        if answers.count == 1 { return answered[0].1 }
        return answered.map { heading, answer in heading.isEmpty ? answer : "\(heading)\n\(answer)" }
            .joined(separator: "\n\n")
    }

    private static func optionText(_ line: String) -> String? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        guard indent.count <= 3 else { return nil }
        let body = line.dropFirst(indent.count)
        if let match = body.prefixMatch(of: /\d{1,3}[.)][ \t]+/) {
            return String(body[match.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if let match = body.prefixMatch(of: /[-*+][ \t]+/) {
            return String(body[match.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func label(_ text: String) -> (String, String?) {
        for marker in ["**", "__"] where text.hasPrefix(marker) {
            let after = text.dropFirst(marker.count)
            guard let close = after.range(of: marker), close.lowerBound > after.startIndex else { continue }
            let label = String(after[..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rest = after[close.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \t-–—:"))
            return (label, rest.isEmpty ? nil : unwrapped(rest))
        }
        return (text, nil)
    }

    private static func headingText(_ line: String) -> String {
        let hashes = line.prefix { $0 == "#" }
        guard !hashes.isEmpty, hashes.count <= 6 else { return line }
        let rest = line.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return line }
        return rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t#"))
    }

    private static func unwrapped(_ text: String) -> String {
        for marker in ["_", "*"] where text.count > 2 && text.hasPrefix(marker) && text.hasSuffix(marker)
            && !text.hasPrefix(marker + marker) {
            return String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}

extension CodexUserQuestion {
    func step(at index: Int, allowsTyping: Bool = true) -> ConversationQuestionStep {
        ConversationQuestionStep(
            id: "codex-question-\(index)", header: nil, text: heading.isEmpty ? nil : heading,
            options: options.map { PermissionQuestionOption(label: $0.label, description: $0.detail) },
            allowsMultipleSelections: false, allowsCustomAnswer: allowsTyping || options.isEmpty, canSkip: false,
            isSecret: false, hint: hint, recommendedOption: recommendedIndex.map { options[$0].label }
        )
    }
}
