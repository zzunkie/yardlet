import Foundation
import Testing
@testable import NativeHarnessClient

struct WindowsCodeRunsTests {
    private static let code = (0..<30).map { "let value\($0) = \"text \($0)\" // line \($0)" }.joined(separator: "\n")

    private func runs(_ code: String) -> CodeRuns {
        CodeRuns(code, TranscriptCodeSyntax.tokens(in: code, language: "swift"))
    }

    private func grow(_ parts: [String]) -> (drawn: [CodeRuns.Piece], made: Int) {
        var shown = CodeRuns(), drawn: [CodeRuns.Piece] = [], made = 0
        for part in parts {
            let change = shown.show(runs(part))
            drawn.removeLast(change.gone)
            drawn += change.new
            made += change.new.count
        }
        return (drawn, made)
    }

    private func growing(_ code: String, by step: Int) -> [String] {
        stride(from: 1, to: code.count, by: step).map { String(code.prefix($0)) } + [code]
    }

    @Test func aGrownBlockEqualsTheOneDrawnAtOnce() {
        let code = Self.code + "\n/* a comment\nover lines */\nlet last = \"over\nlines\""
        #expect(grow(growing(code, by: 7)).drawn == runs(code).pieces)
        #expect(runs(code).pieces.map(\.text).joined() == code)
    }

    @Test func aNewLineLeavesTheLinesBeforeItAlone() {
        let lines = Self.code.components(separatedBy: "\n")
        let parts = lines.indices.map { lines[...$0].joined(separator: "\n") }
        let all = runs(Self.code).pieces.count
        #expect(grow(parts).made <= all + parts.count)
    }

    @Test func theSameCodeDrawsNothing() {
        var shown = runs(Self.code)
        let change = shown.show(runs(Self.code))
        #expect(change.gone == 0)
        #expect(change.new.isEmpty)
    }

    @Test func aBlockThatLosesItsEndGoesBack() {
        #expect(grow(["let a = 1\n``", "let a = 1"]).drawn == runs("let a = 1").pieces)
    }
}
