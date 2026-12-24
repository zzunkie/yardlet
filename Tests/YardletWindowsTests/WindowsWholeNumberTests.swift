import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class WindowsWholeNumberTests: XCTestCase {
    func testANumberThatDoesNotFitTakesTheNearestOne() {
        XCTAssertEqual([Int(saturating: 2.9), Int(saturating: -2.9), Int(saturating: 0)], [2, -2, 0])
        XCTAssertEqual([Int(saturating: 1e300), Int(saturating: -1e300)], [.max, .min])
        XCTAssertEqual([Int(saturating: .infinity), Int(saturating: -.infinity), Int(saturating: .nan)], [.max, .min, 0])
        XCTAssertEqual(Int64(saturating: Double(Int64.max)), .max)
        XCTAssertEqual([UInt64(saturating: Double(UInt64.max)), UInt64(saturating: -5)], [.max, 0])
    }

    func testACountThatDoesNotFitIsNoCount() {
        XCTAssertEqual(JSONValue.number(12.7).unsignedCount, 12)
        XCTAssertEqual(JSONValue.integer(.max).unsignedCount, 9_223_372_036_854_775_808)
        for value in [JSONValue.number(18_446_744_073_709_551_616), .number(1e300), .number(-1), .integer(-1), .string("5")] {
            XCTAssertNil(value.unsignedCount)
        }
    }

    @MainActor
    func testAToolsNumbersNeverEndTheApp() {
        XCTAssertEqual(AppModel.integer(.number(1e300)), .max)
        XCTAssertEqual(AppModel.integer(.number(-1e300)), .min)
        XCTAssertEqual(AppModel.integer(.number(3.2)), 3)
        XCTAssertEqual(ConnectorToolArguments.integer(.number(1e300)), .max)
        XCTAssertEqual(BrowserAgentTools.format(1e300).prefix(4), "1000")
        XCTAssertEqual([BrowserAgentTools.format(12), BrowserAgentTools.format(-0.5)], ["12", "-0.5"])
    }

    func testAMailDateThatCannotBeIsNoDate() {
        XCTAssertEqual(IMAPDate.parse("25-Dec-2026 10:00:00 +0900"), Date(timeIntervalSince1970: 1_798_160_400))
        for text in ["25-Dec-9223372036854775807 10:00:00 +0000", "9223372036854775807-Dec-2026 10:00:00 +0000",
                     "25-Dec-2026 9223372036854775807:00:00 +0000", "25-Dec-2026 -9223372036854775807:00:00 +0000"] {
            XCTAssertNil(IMAPDate.parse(text), text)
        }
    }

    func testTheTokenCountsOfALogMayBeAnyNumber() throws {
        let line = """
            {"type":"assistant","timestamp":"2026-12-25T10:00:00Z","message":{"model":"a","usage":{"input_tokens":9e18,\
            "cache_read_input_tokens":9223372036854775807,"cache_creation_input_tokens":-9e18,"output_tokens":12}}}
            """
        let request = try XCTUnwrap(ClaudeUsageReader.requests(in: [Data(line.utf8)]).first)
        XCTAssertEqual([request.freshInput, request.cacheRead, request.cacheWrite, request.output], [1 << 50, 1 << 50, 0, 12])
        XCTAssertEqual(request.prompt, 1 << 51)
    }

    func testATasksTokenCountsMayBeAnyNumber() throws {
        let usage = JSONValue.object(["input_tokens": .integer(.max), "cache_read_input_tokens": .number(9e18),
                                      "cache_creation_input_tokens": .integer(.max), "output_tokens": .integer(.max)])
        let answer = JSONValue.object(["type": .string("assistant"), "message": .object(["model": .string("a"), "usage": usage])])
        XCTAssertEqual(ClaudeTranscriptContextUsage.latest(in: [answer])?.usedTokens, 3 << 50)
        var cache = try XCTUnwrap(ClaudePromptCacheState(responseStart: usage, at: Date(), previous: nil))
        cache.outputTokens = try XCTUnwrap(ClaudeEventProjector.unsigned(usage["output_tokens"]))
        XCTAssertEqual(cache.contextTokens, 4 << 50)
        XCTAssertEqual(ClaudeEventProjector.unsigned(.integer(1_000_000)), 1_000_000)

        let task = UUID()
        let turns = [Int64.max, .max, -5, 12].map { output in
            RoutingLedgerEntry(kind: .turn, taskID: task, origin: .person, harness: "codex", workspacePath: "C:/work",
                               endedAt: Date(timeIntervalSince1970: 0), outcome: .completed,
                               tokens: RoutingLedgerEntry.Tokens(output: output))
        }
        XCTAssertEqual(RoutingTaskSummary.summaries(from: turns, titles: [:], excerpts: [:]).first?.outputTokens, (2 << 50) + 12)
    }

    func testAnAgentsLineAndAnAccountsResetsMayBeAnyNumber() {
        func input(line: Double) -> String? {
            let place = JSONValue.object(["path": .string("a.swift"), "line": .number(line)])
            return ACPEventProjector().activity(from: .object(["toolCallId": .string("1"), "kind": .string("read"),
                                                               "status": .string("completed"), "locations": .array([place])]))?.input
        }
        XCTAssertEqual(input(line: 12), "a.swift:12")
        XCTAssertEqual(input(line: 1e300), "a.swift:\(Int.max)")
        for (count, expected) in [(3, 3), (1e300, Int.max), (-1e300, 0)] as [(Double, Int)] {
            let limits = JSONValue.object(["rateLimitResetCredits": .object(["availableCount": .number(count)])])
            XCTAssertEqual(HarnessAccountBroker.codexUsageResets(from: limits)?.availableCount, expected)
        }
    }

    func testAPatchMayStartAtAnyLine() {
        let start = "@@ -9223372036854775807 +9223372036854775807,2 @@"
        let lines = UnifiedDiffParser().parse(start + "\n a\n-b\n+c\n+d").lines
        XCTAssertEqual(lines.map(\.kind), [.hunkHeader, .context, .deletion, .addition, .addition])
        XCTAssertEqual(UnifiedDiffParser().parse("@@ -3,2 +4 @@\n a").lines.last?.newLine, 4)
    }

    func testALimitsWindowMayBeAnyLength() {
        XCTAssertEqual(CodexStatusProjection.windowLabel(minutes: 300), L10n.format("%lldh limit", Int64(5)))
        XCTAssertEqual(CodexStatusProjection.windowLabel(minutes: 43_200), L10n.format("%lldmo limit", Int64(1)))
        XCTAssertFalse(CodexStatusProjection.windowLabel(minutes: .max).isEmpty)
    }

    func testAReviewCommentsLinesMayBeAnyNumber() throws {
        func comment(from start: String, to end: String) throws -> [Int] {
            let written = try XCTUnwrap(CodexReviewComment(attributes: ["title": "Check the end", "body": "It can be empty.",
                                                                        "file": "a.swift", "start": start, "end": end,
                                                                        "priority": "1e300"]))
            return [written.startLine, written.endLine]
        }
        XCTAssertEqual(try comment(from: "12", to: "14.0"), [12, 14])
        for number in ["1e300", "99999999999999999999", "-1e300", "nan", "word"] {
            XCTAssertEqual(try comment(from: "12", to: number), [12, 12], number)
            XCTAssertEqual(try comment(from: number, to: "3"), [1, 3], number)
        }
    }
}
