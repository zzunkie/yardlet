import Foundation

/// Reading a sign-in command's terminal output, the same on every platform: the device code it
/// shows, whether it waits for a choice, and its text without terminal escapes.
extension AccountLoginController {
    nonisolated private static let deviceCode = try! NSRegularExpression(
        pattern: #"(?i:\bcode\b|코드)[^\r\nA-Za-z0-9]{0,12}([0-9]{3} [0-9]{3}|[A-Z0-9]{4,}(?:-[A-Z0-9]{4,})?)(?![\w-])"#
    )

    nonisolated static func firstDeviceCode(in value: String) -> String? {
        let normalized = stripANSI(value)
        for match in deviceCode.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
            guard let range = Range(match.range(at: 1), in: normalized) else { continue }
            let code = normalized[range]
            if code.contains(where: { $0.isNumber || $0 == "-" }) { return String(code) }
        }
        return nil
    }

    nonisolated static func outputRequiresInput(_ value: String, automaticPrompt: String? = nil) -> Bool {
        let rail = CharacterSet(charactersIn: "│┃└╰ \t")
        func isOption(_ text: String) -> Bool {
            text.hasPrefix("●") || text.hasPrefix("○") || text.hasPrefix("❯") || text.hasPrefix(">")
                || text.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) != nil
        }
        let navigationHint = #"^(?:use\s+)?(?:[↑↓/ ]+|arrow keys|up/down)(?:\s+to)?\s+(?:navigate|move|select)\b"#
        var normalized = stripANSI(value).lowercased()
        if let automaticPrompt, let prompt = normalized.range(of: automaticPrompt.lowercased(), options: .backwards) {
            // The CLI may keep the answered prompt and its choices in scrollback.
            let afterPrompt = normalized[prompt.upperBound...].split(separator: "\n")
            normalized = afterPrompt.drop(while: { line in
                let choice = line.trimmingCharacters(in: rail)
                return choice.isEmpty || isOption(choice)
            }).joined(separator: "\n")
        }

        // A menu may end in choices, a navigation hint and a frame edge. Look back through
        // them for its question, stopping at any newer status or completed prompt.
        var hasRadioChoice = false
        for line in normalized.split(separator: "\n").reversed() {
            let text = line.trimmingCharacters(in: rail)
            if text.isEmpty { continue }
            let row = line.trimmingCharacters(in: .whitespaces)
            if row.hasPrefix("└") || row.hasPrefix("╰") || text.hasPrefix("◇") || text.hasPrefix("✔")
                || text.hasPrefix("connecting") || text.hasPrefix("opening browser") { return false }
            if text.hasPrefix("●") || text.hasPrefix("○") {
                hasRadioChoice = true
                continue
            }

            let prompt: String
            if let marker = text.first, "?>❯".contains(marker), text.dropFirst().first?.isWhitespace == true {
                prompt = text.dropFirst().trimmingCharacters(in: .whitespaces)
            } else {
                prompt = text
            }
            if prompt.hasPrefix("◆") { return true }
            if prompt.range(of: #"\[(?:y/n|n/y)\]\s*[:?]?$"#, options: .regularExpression) != nil { return true }
            if prompt.range(of: #"^enter (?:api key|start url|region)\s*[:?]?\s*$"#, options: .regularExpression) != nil {
                return true
            }
            if ["select credential", "select login method", "select authentication method", "login method",
                "choose a provider", "select a provider", "select provider", "press enter"
            ].contains(where: { prompt.hasPrefix($0) }) { return true }

            let indented = line.first?.isWhitespace == true || row.hasPrefix("│") || row.hasPrefix("┃")
            if indented || isOption(text) || text.range(of: navigationHint, options: .regularExpression) != nil {
                continue
            }
            return hasRadioChoice
        }
        return hasRadioChoice
    }

    nonisolated static func stripANSI(_ value: String) -> String {
        value.replacingOccurrences(
            of: "\\x1B(?:\\[[0-?]*[ -/]*[@-~]|\\][^\\x07]*(?:\\x07|\\x1B\\\\))",
            with: "",
            options: .regularExpression
        ).replacingOccurrences(of: "\r", with: "")
    }
}
