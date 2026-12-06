import Foundation

struct ConversationScheduledTaskMessage: Equatable, Sendable {
    var instructions: String
    var automationID: String?
    var currentTimeISO: String
    var claudeSchedule: ClaudeScheduledPrompt.Kind? = nil

    static func parse(_ text: String) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<heartbeat>"), trimmed.hasSuffix("</heartbeat>"),
              let time = CodexAutomationMarkup.firstElement("current_time_iso", in: trimmed),
              let instructions = CodexAutomationMarkup.firstElement("instructions", in: trimmed)
        else { return nil }
        return Self(
            instructions: instructions,
            automationID: CodexAutomationMarkup.firstElement("automation_id", in: trimmed),
            currentTimeISO: time
        )
    }
}

struct CodexHeartbeatReply: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case notify
        case dontNotify
    }

    let decision: Decision
    let visibleText: String
    let notificationMessage: String?

    static func parse(_ text: String) -> Self? {
        guard let visible = CodexAutomationMarkup.textOutsideHeartbeats(text),
              let element = CodexAutomationMarkup.lastHeartbeat(in: text),
              let decision = CodexAutomationMarkup.decision(in: element) else { return nil }
        let message = CodexAutomationMarkup.message(in: element)
        return Self(decision: decision, visibleText: visible, notificationMessage: message.isEmpty ? nil : message)
    }

    static func parseInHeartbeatTurn(_ text: String) -> Self? {
        let unwrapped = CodexAutomationMarkup.firstMatch(#"^<!\[CDATA\[ ([\s\S]*) \]\]>$"#, in: text, group: 1) ?? text
        if unwrapped.trimmingCharacters(in: .whitespacesAndNewlines) == "DONT_NOTIFY" {
            return Self(decision: .dontNotify, visibleText: "", notificationMessage: nil)
        }
        return parse(text)
    }

    func shownText(display: String) -> String? {
        let display = display.trimmingCharacters(in: .whitespacesAndNewlines)
        if !display.isEmpty { return display }
        if let message = notificationMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
            return message
        }
        return decision == .dontNotify ? L10n.string("Heartbeat completed quietly.") : nil
    }
}

enum ConversationAutomationText {
    static func agentMessage(
        _ text: String, harness: HarnessKind, inHeartbeatTurn: Bool, isStreaming: Bool
    ) -> String? {
        if CodexAutomationMarkup.isSkippedCompletion(text) {
            return isStreaming ? nil : L10n.string("No update from this run")
        }
        guard harness == .codex else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("<heartbeat>"), trimmed.hasSuffix("</heartbeat>"),
                  let reply = CodexHeartbeatReply.parse(trimmed) else { return text }
            return reply.shownText(display: reply.visibleText)
        }
        var display = text
        if !isStreaming || inHeartbeatTurn {
            let reply = inHeartbeatTurn ? CodexHeartbeatReply.parseInHeartbeatTurn(text) : CodexHeartbeatReply.parse(text)
            if let reply {
                display = reply.visibleText
            } else if inHeartbeatTurn {
                display = CodexAutomationMarkup.heartbeatFallback(text) ?? text
            }
            if inHeartbeatTurn, isStreaming { display = CodexAutomationMarkup.beforeStreamingHeartbeat(display) }
            if let reply {
                guard let shown = reply.shownText(display: display) else { return nil }
                display = shown
            }
        }
        display = CodexDirectiveMarkup.displayText(display, isStreaming: isStreaming)
        guard display != text else { return text }
        return display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : display
    }
}

enum CodexDirectiveMarkup {
    static let hiddenNames: Set<String> = [
        "inbox-item", "archive-thread", "thread-purpose-changed", "created-thread",
        "git-stage", "git-commit", "git-create-branch", "git-push", "git-create-pr", "pr-auto-fix-progress",
        "codex-realtime-inline", "codex-live-vis"
    ]

    static let streamingHiddenNames: Set<String> = hiddenNames.union(["code-comment"])

    static func displayText(_ text: String, isStreaming: Bool) -> String {
        guard text.contains("::") || (isStreaming && text.contains(":codex-")) else { return text }
        let lines = text.components(separatedBy: "\n")
        var kept: [String] = []
        var fence: (marker: Character, length: Int)?
        var removed = false
        var openCards: [Int] = []
        for (index, line) in lines.enumerated() {
            if let open = fence {
                if let marker = fenceMarker(line), marker.character == open.marker, marker.length >= open.length,
                   marker.rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fence = nil
                }
                kept.append(line)
                continue
            }
            if let marker = fenceMarker(line), marker.character == "~" || !marker.rest.contains("`") {
                fence = (marker.character, marker.length)
                kept.append(line)
                continue
            }
            let isLast = index == lines.count - 1
            let hides = isStreaming
                ? beginsHiddenDirective(line, isLast: isLast) || (isLast && mayBecomeDrawnDirective(line))
                : directiveName(ofWholeLine: line).map(hiddenNames.contains) ?? false
            if hides {
                removed = true
                continue
            }
            var shown = line
            if isStreaming {
                if let directive = CodexDirectiveSyntax.wholeLine(line, colons: 3),
                   CodexMessageDirectives.containerNames.contains(directive.name) {
                    openCards.append(kept.count)
                } else if CodexDirectiveSyntax.opensContainer(line) {
                    openCards.append(-1)
                } else if CodexDirectiveSyntax.isContainerClose(line), !openCards.isEmpty {
                    openCards.removeLast()
                }
                if isLast {
                    shown = beforeOpenInlineDirective(line)
                    if shown != line { removed = true }
                }
            }
            kept.append(shown)
        }
        for position in openCards.reversed() where position >= 0 {
            kept.remove(at: position)
            removed = true
        }
        guard removed else { return text }
        var result = kept.joined(separator: "\n")
        while result.contains("\n\n\n") { result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mayBecomeDrawnDirective(_ line: String) -> Bool {
        let start = line.drop { $0 == " " }
        guard line.count - start.count <= 3, start.hasPrefix("::") else { return false }
        let colons = start.prefix { $0 == ":" }.count
        guard colons == 2 || colons == 3 else { return false }
        let names = colons == 2 ? CodexMessageDirectives.lineNames : CodexMessageDirectives.containerNames
        let afterColons = start.dropFirst(colons)
        let name = leadingName(afterColons, allowsLeadingDigit: true)
        if name.count == afterColons.count { return names.contains { $0.hasPrefix(name) } }
        return names.contains(name) && CodexDirectiveSyntax.wholeLine(line, colons: colons) == nil
    }

    private static func beforeOpenInlineDirective(_ line: String) -> String {
        var cut = line.endIndex
        for name in CodexMessageDirectives.inlineNames {
            guard let found = line.range(of: ":\(name)", options: .backwards) else { continue }
            if found.lowerBound > line.startIndex, line[line.index(before: found.lowerBound)] == ":" { continue }
            let next = found.upperBound
            guard next == line.endIndex || line[next] == "{" || line[next] == "[" else { continue }
            if CodexDirectiveSyntax.read(line, from: line.index(after: found.lowerBound)) == nil {
                cut = min(cut, found.lowerBound)
            }
        }
        return String(line[..<cut])
    }

    static func directiveName(ofWholeLine line: String) -> String? {
        var rest = Substring(line)
        let indent = rest.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        rest = rest.dropFirst(indent.count)
        guard rest.hasPrefix("::"), !rest.hasPrefix(":::") else { return nil }
        rest = rest.dropFirst(2)
        let name = leadingName(rest)
        guard !name.isEmpty else { return nil }
        rest = rest.dropFirst(name.count)
        if rest.first == "[" {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            rest = rest[rest.index(after: close)...]
        }
        guard rest.first == "{" else { return nil }
        var inQuote = false
        var index = rest.index(after: rest.startIndex)
        while index < rest.endIndex {
            let character = rest[index]
            if character == "\"" {
                inQuote.toggle()
            } else if character == "}", !inQuote {
                let after = rest[rest.index(after: index)...]
                return after.allSatisfy(\.isWhitespace) ? name : nil
            }
            index = rest.index(after: index)
        }
        return nil
    }

    private static func beginsHiddenDirective(_ line: String, isLast: Bool) -> Bool {
        let start = line.drop { $0.isWhitespace }
        guard start.hasPrefix("::"), !start.hasPrefix(":::") else { return false }
        let afterColons = start.dropFirst(2)
        let name = leadingName(afterColons, allowsLeadingDigit: true)
        if isLast, name.count == afterColons.count {
            return streamingHiddenNames.contains { $0.hasPrefix(name) }
        }
        return streamingHiddenNames.contains(name)
    }

    private static func leadingName(_ text: Substring, allowsLeadingDigit: Bool = false) -> String {
        var name = ""
        for character in text {
            let isLetter = character.isASCII && character.isLetter
            let isNameCharacter = isLetter || (character.isASCII && character.isNumber) || character == "-" || character == "_"
            if name.isEmpty, !isLetter, !allowsLeadingDigit { break }
            guard isNameCharacter else { break }
            name.append(character)
        }
        return name
    }

    private static func fenceMarker(_ line: String) -> (character: Character, length: Int, rest: Substring)? {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        let body = line.dropFirst(indent.count)
        guard let first = body.first, first == "`" || first == "~" else { return nil }
        let run = body.prefix { $0 == first }
        guard run.count >= 3 else { return nil }
        return (first, run.count, body.dropFirst(run.count))
    }
}

enum CodexAutomationMarkup {
    static func firstElement(_ name: String, in text: String) -> String? {
        firstMatch("<\(name)>([\\s\\S]*?)</\(name)>", in: text, group: 1, options: [.caseInsensitive])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func textOutsideHeartbeats(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let unfenced = replacing(#"```(?:xml)?\s*<heartbeat>[\s\S]*?</heartbeat>\s*```"#, in: trimmed)
        let outside = replacing(#"<heartbeat>[\s\S]*?</heartbeat>"#, in: unfenced)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return outside == trimmed ? nil : outside
    }

    static func lastHeartbeat(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expression = try? NSRegularExpression(pattern: #"<heartbeat>[\s\S]*?</heartbeat>"#,
                                                        options: [.caseInsensitive]) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let last = expression.matches(in: trimmed, range: range).last,
              let found = Range(last.range, in: trimmed) else { return nil }
        return String(trimmed[found])
    }

    static func decision(in element: String) -> CodexHeartbeatReply.Decision? {
        firstMatch(#"<decision>\s*(NOTIFY|DONT_NOTIFY)\s*</decision>"#, in: element, group: 1, options: [.caseInsensitive])
            .map { $0.uppercased() == "NOTIFY" ? .notify : .dontNotify }
    }

    static func message(in element: String) -> String {
        let message = (firstMatch(#"<message>\s*([\s\S]*?)\s*</message>"#, in: element, group: 1,
                                  options: [.caseInsensitive]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return firstMatch(#"^<!\[CDATA\[([\s\S]*)\]\]>$"#, in: message, group: 1)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? message
    }

    static func heartbeatFallback(_ text: String) -> String? {
        guard let outside = textOutsideHeartbeats(text) else { return nil }
        if !outside.isEmpty { return outside }
        return lastHeartbeat(in: text).map(message(in:)) ?? ""
    }

    static func beforeStreamingHeartbeat(_ text: String) -> String {
        var cut = text.range(of: "<heartbeat>", options: .caseInsensitive)?.lowerBound
        if cut == nil, let lastOpen = text.lastIndex(of: "<"),
           "<heartbeat>".hasPrefix(text[lastOpen...].lowercased()) {
            cut = lastOpen
        }
        guard let cut else {
            guard let fence = text.range(of: #"```(?:x(?:m(?:l)?)?)?\s*$"#, options: [.regularExpression, .caseInsensitive])
            else { return text }
            let before = text[..<fence.lowerBound]
            guard before.components(separatedBy: "```").count % 2 == 1 else { return text }
            return before.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return replacing(#"```(?:xml)?\s*$"#, in: String(text[..<cut]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSkippedCompletion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("::"), trimmed.hasSuffix("::"), trimmed.count > 4 else { return false }
        return trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines) == "SKIP_COMPLETION"
    }

    static func firstMatch(
        _ pattern: String, in text: String, group: Int, options: NSRegularExpression.Options = []
    ) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    private static func replacing(_ pattern: String, in text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
        )
    }
}
