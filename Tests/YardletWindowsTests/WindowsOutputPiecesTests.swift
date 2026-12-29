import Testing
@testable import NativeHarnessClient

struct WindowsOutputPiecesTests {
    private func pieces(_ text: String) -> [String] {
        var cuts = OutputCuts(text), found: [String] = []
        while !cuts.isEmpty { found.append(cuts.next()) }
        return found
    }

    @Test func shortOutputStaysWhole() {
        #expect(pieces("one\ntwo\n") == ["one\ntwo\n"])
        #expect(pieces("").isEmpty)
        let exact = String(repeating: "a", count: OutputCuts.length)
        #expect(pieces(exact) == [exact])
    }

    @Test func longOutputIsCutAtLineEndsAndKeepsEveryLine() {
        let text = (0..<9_000).map { "line \($0)" }.joined(separator: "\r\n")
        let found = pieces(text)
        #expect(found.count > 2)
        #expect(found.joined(separator: "\r\n") == text)
        #expect(found.allSatisfy { $0.count <= OutputCuts.length + OutputCuts.reach })
    }

    @Test func aMailIsCopiedWholeOnlyWhenAWholePieceIsChosen() {
        #expect(MailWords.isWhole("one\rtwo", of: "one\ntwo\n"))
        #expect(!MailWords.isWhole("one", of: "one\ntwo"))
        #expect(!MailWords.isWhole("", of: ""))
    }

    @Test func outputWithoutLinesIsCutAnyway() {
        let text = String(repeating: "x", count: 3 * OutputCuts.length + 5)
        let found = pieces(text)
        #expect(found.count == 4)
        #expect(found.joined() == text)
    }
}
