import Foundation

extension AccountLoginController {
    nonisolated private static let address = try! NSRegularExpression(
        pattern: #"https://[A-Za-z0-9\[][A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*"#
    )
    nonisolated private static let closingMarks: [Character: Character] = [")": "(", "]": "["]

#if !canImport(Darwin)
    nonisolated static func firstHTTPSURL(in value: String) -> URL? { firstSignInPage(of: addresses(in: value)) }
#endif

    nonisolated static func addresses(in value: String) -> [URL] {
        address.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { match in
            guard let range = Range(match.range, in: value) else { return nil }
            var words = value[range]
            while let last = words.last {
                if let opening = closingMarks[last] {
                    guard words.count(where: { $0 == last }) > words.count(where: { $0 == opening }) else { break }
                } else if !".,;:!?'".contains(last) {
                    break
                }
                words.removeLast()
            }
            return URL(string: String(words)).flatMap { $0.host?.isEmpty == false ? $0 : nil }
        }
    }

    nonisolated static func firstSignInPage(of addresses: [URL]) -> URL? {
        let candidates = addresses.filter { url in
            guard url.scheme == "https" else { return false }
            let parts = (url.host?.lowercased().components(separatedBy: ".") ?? [])
                + url.path.lowercased().components(separatedBy: "/")
            return !parts.contains { $0.hasPrefix("terms") || $0.contains("privacy")
                || ["docs", "documentation", "policies", "tos"].contains($0) }
        }
        return candidates.first(where: isSignInURL) ?? candidates.first
    }

    nonisolated static func signInPage(in output: String, after found: URL?) -> URL? {
        guard let url = firstHTTPSURL(in: output) else { return found }
        guard let found else { return url }
        let goesOn = isSignInURL(found) ? url.absoluteString.hasPrefix(found.absoluteString) : isSignInURL(url)
        return goesOn ? url : found
    }

    nonisolated private static func isSignInURL(_ url: URL) -> Bool {
        let hostLabel = url.host?.lowercased().split(separator: ".").first
        if let hostLabel, ["accounts", "auth", "login"].contains(String(hostLabel)) { return true }
        let authPaths = ["oauth", "oauth2", "authorize", "login", "device", "signin", "sso", "auth"]
        return url.path.lowercased().split(separator: "/").contains { authPaths.contains(String($0)) }
    }

    nonisolated static func runningPhase(_ interaction: AccountConnectionInteraction, page: URL?, output: String,
                                         automaticPrompt: String?, opensBrowser: Bool) -> AccountConnectionPhase {
        if interaction == .terminalRequired { return .inputRequired }
        if page != nil { return .browserHandoff }
        if outputRequiresInput(output, automaticPrompt: automaticPrompt) { return .inputRequired }
        return opensBrowser ? .browserHandoff : .preparing
    }

    nonisolated static func joiningAddresses(in output: String, columns: Int) -> String {
        var lines: [String] = []
        var goesOn = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let indent = line.prefix { $0 == " " }.count
            let words = line.trimmingCharacters(in: .whitespaces)
            let widthOfLastRow = (indent + words.count - 1) % max(1, columns) + 1
            let isRest = !words.isEmpty && words.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 }
                && !words.hasPrefix("https://")
            if goesOn, isRest, let last = lines.indices.last {
                lines[last] += words
            } else {
                lines.append(line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
                goesOn = false
            }
            let endsInAddress = goesOn || words.range(of: #"https://[!-~]*$"#, options: .regularExpression) != nil
            goesOn = endsInAddress && widthOfLastRow + indent >= columns - 1
        }
        return lines.joined(separator: "\n")
    }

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
            let afterPrompt = normalized[prompt.upperBound...].split(separator: "\n")
            normalized = afterPrompt.drop(while: { line in
                let choice = line.trimmingCharacters(in: rail)
                return choice.isEmpty || isOption(choice)
            }).joined(separator: "\n")
        }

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
