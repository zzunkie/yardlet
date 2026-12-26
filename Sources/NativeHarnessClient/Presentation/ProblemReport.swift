import Foundation

enum ProblemReport {
    static let formURL = URL(string: "https://github.com/zzunkie/yardlet/issues/new")!
    static let template = "bug_report.yml"
#if os(Windows)
    static let maximumURLLength = 2000
#else
    static let maximumURLLength = 6000
#endif
    static let reportedHarnesses: [HarnessKind] = [.claudeCode, .codex, .antigravityCLI]

    struct Facts: Equatable {
        var yardlet: String
        var system: String
        var agents: [Agent]
    }

    struct Agent: Equatable {
        var name: String
        var version: String?
    }

    @MainActor
    static func agents(with harness: HarnessKind?, runtimeSelections: RuntimeSelectionStore) -> [Agent] {
        var seen = Set<HarnessKind>()
        return ((harness.map { [$0] } ?? []) + reportedHarnesses).filter { seen.insert($0).inserted }.map { harness in
            Agent(name: harness.displayName,
                  version: runtimeSelections.selectedURL(for: harness).flatMap(runtimeSelections.cachedVersion(of:)))
        }
    }

    static func url(facts: Facts, harness: HarnessKind?, message: String?) -> URL {
        url(facts: facts, problem: harness.flatMap { harness in
            message.map { Problem(harness: harness.displayName, message: $0) }
        })
    }

    struct Problem: Equatable {
        var harness: String
        var message: String
    }

    struct Redaction {
        var homePath: String
        var userNames: [String]

        static var current: Redaction {
            Redaction(homePath: NSHomeDirectory(), userNames: [NSUserName(), NSFullUserName()])
        }

        func apply(_ text: String) -> String {
            var text = text
            for home in homeSpellings { text = text.replacingOccurrences(of: home, with: "~", options: homeComparison) }
            let patterns: [(String, String)] = [
                (#"([/\\]+)(Users|home)([/\\]+)[^/\\\s"'`]+"#, "$1$2$3<user>"),
                (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<email>"),
                (#"(?=[A-Za-z0-9_\-]*[0-9])(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{32,}"#, "<redacted>"),
            ]
            for (pattern, template) in patterns {
                text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
            }
            for name in userNames + homeName where name.trimmingCharacters(in: .whitespaces).count >= 3 {
                text = text.replacingOccurrences(of: #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#,
                                                 with: "<user>", options: [.regularExpression, .caseInsensitive])
            }
            return text
        }

        private var homeName: [String] { homePath.split { $0 == "/" || $0 == "\\" }.suffix(1).map(String.init) }

        private var isWindowsHome: Bool { homePath.dropFirst().hasPrefix(":") }

        private var homeComparison: String.CompareOptions { isWindowsHome ? .caseInsensitive : [] }

        private var homeSpellings: [String] {
            guard homePath.count > 1 else { return [] }
            guard isWindowsHome else { return [homePath] }
            let slashes = homePath.replacingOccurrences(of: "\\", with: "/")
            let inShell = "/" + slashes.prefix(1) + slashes.dropFirst(2)
            return [slashes.replacingOccurrences(of: "/", with: "\\\\"), slashes.replacingOccurrences(of: "/", with: "\\"),
                    "/" + slashes, slashes, "/mnt" + inShell, inShell]
        }
    }

    static func url(facts: Facts, problem: Problem? = nil, redaction: Redaction = .current) -> URL {
        guard let problem else { return address(fields(facts: facts, problem: nil, redaction: redaction)) }
        let message = redaction.apply(problem.message.trimmingCharacters(in: .whitespacesAndNewlines))
        func url(keeping count: Int) -> URL {
            let kept = count < message.count ? String(message.prefix(count)) + "\n…" : message
            return address(fields(facts: facts, problem: Problem(harness: problem.harness, message: kept),
                                  redaction: redaction))
        }
        let whole = url(keeping: message.count)
        guard whole.absoluteString.count > maximumURLLength else { return whole }
        var low = 0, high = message.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if url(keeping: middle).absoluteString.count <= maximumURLLength { low = middle } else { high = middle - 1 }
        }
        return url(keeping: low)
    }

    private static func fields(facts: Facts, problem: Problem?, redaction: Redaction) -> [(String, String)] {
        let agents = problem.map { problem in
            [facts.agents.first { $0.name == problem.harness } ?? Agent(name: problem.harness)]
        } ?? facts.agents.filter { $0.version != nil }
        var fields: [(String, String)] = [
            ("version", redaction.apply(facts.yardlet)),
            ("macos", redaction.apply(facts.system)),
        ]
        let agentLine = agents.map { [$0.name, $0.version].compactMap { $0 }.joined(separator: " ") }.joined(separator: ", ")
        if !agentLine.isEmpty { fields.append(("agent", redaction.apply(agentLine))) }
        if let problem {
            let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: problem.message) + 1))
            fields.append(("what-happened", "\(problem.harness) showed this error in Yardlet:\n\n\(fence)text\n\(problem.message)\n\(fence)\n"))
        }
        return fields
    }

    private static func address(_ fields: [(String, String)]) -> URL {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = ([("template", template)] + fields)
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
            .joined(separator: "&")
        return URL(string: formURL.absoluteString + "?" + query)!
    }

    private static func longestBacktickRun(in text: String) -> Int {
        var longest = 0, current = 0
        for character in text {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }
}
