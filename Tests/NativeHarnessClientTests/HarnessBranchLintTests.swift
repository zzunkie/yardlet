import Foundation
import XCTest

final class HarnessBranchLintTests: XCTestCase {
    private static let folders = ["Views/", "WinUI/", "Remote/"]

    private static let allowed: [String: Int] = [
        "Remote/AppModelRemoteBridge+FileRewind.swift": 1,
        "Remote/AppModelRemoteBridge+NextSteps.swift": 2,
        "Remote/AppModelRemoteBridge+Rail.swift": 2,
        "Remote/AppModelRemoteBridge+Schedules.swift": 6,
        "Remote/AppModelRemoteBridge+Settings.swift": 1,
        "Remote/AppModelRemoteBridge+Subtasks.swift": 1,
        "Remote/AppModelRemoteBridge+Suggestions.swift": 1,
        "Remote/AppModelRemoteBridge+TaskActions.swift": 1,
        "Remote/AppModelRemoteBridge+TaskControls.swift": 6,
        "Remote/AppModelRemoteBridge+UsageReset.swift": 2,
        "Remote/AppModelRemoteBridge.swift": 5,
        "Remote/Client/RemoteNewTaskForm.swift": 2,
        "Remote/Client/RemoteScheduleSaving.swift": 1,
        "Remote/Client/RemoteSuggestionOptions.swift": 1,
        "Views/AccountCenterView.swift": 3,
        "Views/AppShell/HomeSurface.swift": 1,
        "Views/AppShell/TaskHeader.swift": 1,
        "Views/AppShell/TaskSurface.swift": 6,
        "Views/MainWindow.swift": 5,
        "Views/OtherAppImportSheet.swift": 1,
        "Views/ProviderConnectionsView.swift": 1,
        "Views/Remote/RemoteHostWindow.swift": 1,
        "Views/Remote/RemoteSchedules+Editing.swift": 3,
        "Views/Remote/RemoteTaskActionAlerts.swift": 2,
        "Views/Schedules/ScheduledTaskEditor.swift": 2,
        "Views/SessionRail/SessionRailHost.swift": 1,
        "WinUI/HarnessSignIn.swift": 2,
        "WinUI/ImportConversationPane.swift": 3,
        "WinUI/TaskConversationPane.swift": 1,
        "WinUI/NewTaskPane.swift": 1,
        "WinUI/NewTaskParts.swift": 1,
        "WinUI/QAHarnessCheck.swift": 1,
        "WinUI/TaskComposer.swift": 4,
        "WinUI/TaskHeader.swift": 1,
        "WinUI/TaskSource.swift": 1
    ]

    private static let patterns = [
        #"\bharness\s*(?:==|!=)"#,
        #"(?:==|!=)\s*[\w.$]*\bharness\b"#,
        #"\bswitch\s+[\w.$]*\bharness\b"#
    ]

    func testScreensDoNotCompareHarnesses() throws {
        let sources = try Self.sources()
        XCTAssertTrue(sources.keys.contains("Views/Composer/PromptComposer.swift"), "The composer was not scanned")
        for (path, text) in sources.sorted(by: { $0.key < $1.key }) {
            let found = try Self.comparisons(in: text)
            let allowed = Self.allowed[path] ?? 0
            XCTAssertLessThanOrEqual(found.count, allowed,
                "\(path) compares harnesses: \(found.joined(separator: " | ")). "
                    + "Read the harness's options from its projection instead.")
        }
    }

    func testAllowedComparisonsOnlyShrink() throws {
        let sources = try Self.sources()
        for (path, count) in Self.allowed.sorted(by: { $0.key < $1.key }) {
            guard let text = sources[path] else {
                XCTFail("\(path) is gone; remove it from the allowed comparisons")
                continue
            }
            XCTAssertEqual(try Self.comparisons(in: text).count, count,
                           "\(path) has fewer comparisons now; lower its allowance")
        }
    }

    func testTheScannerCatchesEachForm() throws {
        let sample = """
        if harness == .codex { }
        guard session.harness != .claudeCode else { return }
        let codex = sessions.filter { $0.harness == .codex }
        if .codex == draft.harness { }
        switch session.harness { default: break }
        // harness == .codex in a comment is not a comparison
        let options = Projection.make(harness: harness, session: session)
        """
        XCTAssertEqual(try Self.comparisons(in: sample).count, 5)
    }

    func testBotEngineTreatsHarnessesAsOpaqueIDs() throws {
        let sources = try Self.sources(in: ["Bots/"], skippingProjections: false)
        XCTAssertTrue(sources.keys.contains("Bots/BotDefinitionStore.swift"), "The bot engine was not scanned")
        let names = try Self.harnessNames()
        XCTAssertTrue(names.contains("codex") && names.contains("claudeCode"), "The harness list was not read")
        for (path, text) in sources.sorted(by: { $0.key < $1.key }) {
            let found = try Self.comparisons(in: text) + Self.harnessMentions(in: text, names: names)
            XCTAssertTrue(found.isEmpty, "\(path) names a harness: \(found.joined(separator: " | ")). "
                + "Bot code reads agents as opaque IDs; put what differs in the harness's descriptor.")
        }
        let sample = """
        if definition.agent == HarnessKind.codex.rawValue { }
        let id = "claude-code"
        guard kind != .antigravityCLI else { return }
        let agent = definition.agent ?? "opaque"
        """
        XCTAssertEqual(try Self.harnessMentions(in: sample, names: names).count, 3)
    }

    private static func harnessNames() throws -> Set<String> {
        let text = try String(contentsOf: root().appending(path: "Domain/HarnessKind.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"static let (\w+) = HarnessKind\(rawValue: "([^"]+)"\)"#)
        var names = Set<String>()
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            for group in 1...2 {
                if let range = Range(match.range(at: group), in: text) { names.insert(String(text[range])) }
            }
        }
        return names
    }

    private static func harnessMentions(in source: String, names: Set<String>) throws -> [String] {
        let words = names.sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let brands = "claude|codex|antigravity|gemini|opencode|kimi|grok|hermes|kiro"
        let expression = try NSRegularExpression(
            pattern: #"\bHarnessKind\b|\.(?:\#(words))\b|"(?:\#(words))"|(?i:\#(brands))"#)
        return source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .filter { expression.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func comparisons(in source: String) throws -> [String] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let expressions = try patterns.map { try NSRegularExpression(pattern: $0) }
        return lines.filter { line in
            let range = NSRange(line.startIndex..., in: line)
            return expressions.contains { $0.firstMatch(in: line, range: range) != nil }
        }.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func root() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NativeHarnessClient", directoryHint: .isDirectory).standardizedFileURL
    }

    private static func sources(in folders: [String] = folders, skippingProjections: Bool = true) throws -> [String: String] {
        let root = root()
        let rootPath = root.path(percentEncoded: false)
        var sources: [String: String] = [:]
        for folder in folders {
            let directory = root.appending(path: folder, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in enumerator
            where url.pathExtension == "swift" && !(skippingProjections && url.lastPathComponent.hasSuffix("Projection.swift")) {
                let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(rootPath.count))
                sources[path] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return sources
    }
}
