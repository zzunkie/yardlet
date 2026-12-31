import Testing
@testable import NativeHarnessClient

struct WindowsOutputBlocksTests {
    private func lines(_ range: Range<Int>, end: String = "\n") -> String { range.map { "line \($0)\(end)" }.joined() }

    private func blocks(_ texts: String..., isCut: Bool = true) -> [OutputBlocks] {
        var output = OutputBlocks()
        return texts.map {
            output.show($0, isCut: isCut)
            return output
        }
    }

    private func ids(_ output: OutputBlocks) -> [Int] { output.blocks.map(\.id) }

    @Test func linesAreCutIntoBlocksThatShowTheSameText() {
        let text = lines(0..<250), output = blocks(text)[0]
        #expect(output.blocks.map(\.lines) == [100, 100, 50])
        #expect(output.blocks.map(\.text).joined(separator: "\n") == text)
        #expect(blocks("")[0].blocks.isEmpty)
    }

    @Test func newLinesChangeOnlyTheLastBlock() {
        let found = blocks(lines(0..<250), lines(0..<320))
        #expect(ids(found[1]) == [0, 1, 2, 3])
        #expect(found[0].blocks[..<2] == found[1].blocks[..<2])
        #expect(found[1].blocks.map(\.lines) == [100, 100, 100, 20])
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == lines(0..<320))
    }

    @Test func aBlockStaysWholeUntilAllItsLinesAreCutOff() {
        let found = blocks(lines(0..<350), lines(30..<350), lines(130..<350), lines(200..<350))
        #expect(found[1].blocks == found[0].blocks)
        #expect(ids(found[2]) == [1, 2, 3])
        #expect(found[2].blocks == Array(found[0].blocks[1...]))
        #expect(found[3].blocks == Array(found[0].blocks[2...]))
    }

    @Test func aCutAndNewLinesAtOnceChangeOnlyTheEnds() {
        let found = blocks(lines(0..<350), lines(130..<420), lines(131..<421))
        #expect(ids(found[1]) == [1, 2, 3, 4])
        #expect(found[1].blocks[..<2] == found[0].blocks[1..<3])
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == lines(100..<420))
        #expect(found[2].blocks[..<3] == found[1].blocks[..<3])
        #expect(found[2].blocks.map(\.text).joined(separator: "\n") == lines(100..<421))
    }

    @Test func linesThatAreMostlyNewAreShownWithoutOldOnes() {
        let found = blocks(lines(0..<150), lines(120..<300))
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == lines(120..<300))
        #expect(found[1].blocks[0].id == 1)
        #expect(found[1].blocks[0].lostStart)
    }

    @Test func aCutBehindAKeptStartLeavesTheStart() {
        let start = lines(0..<150) + "[output truncated]\n"
        let found = blocks(start + lines(200..<450), start + lines(270..<460), start + lines(271..<461), isCut: false)
        #expect(found[1].blocks[0] == found[0].blocks[0])
        #expect(ids(found[1]).last == ids(found[0]).last)
        #expect(found[2].blocks.dropLast() == found[1].blocks.dropLast())
        let shown = found[2].blocks.map(\.text).joined(separator: "\n")
        #expect(shown.hasPrefix(start) && shown.hasSuffix(lines(271..<461)))
    }

    @Test func aGrowingLineStaysInItsBlock() {
        let long = String(repeating: "x", count: 3 * OutputBlocks.mostBytes)
        let found = blocks(long, long + "y", long + "yz\nnext")
        #expect(ids(found[1]) == [0])
        #expect(found[1].blocks[0].text == long + "y")
        #expect(ids(found[2]) == [0, 1])
        #expect(found[2].blocks.map(\.text) == [long + "yz", "next"])
        let cut = blocks(lines(0..<220) + "do", lines(100..<220) + "done")
        #expect(ids(cut[1]) == [1, 2])
        #expect(cut[1].blocks[1].text == lines(200..<220) + "done")
    }

    @Test func longLinesMakeSmallerBlocks() {
        let line = String(repeating: "x", count: 999) + "\n"
        #expect(blocks(String(repeating: line, count: 20))[0].blocks.map(\.lines) == [8, 8, 4])
    }

    @Test func windowsLineEndsAreOneEnd() {
        let text = lines(0..<150, end: "\r\n")
        let found = blocks(text, text + "a\r", text + "a\r\nb")
        #expect(found[0].blocks.map(\.lines) == [100, 50])
        #expect(found[0].blocks.map(\.text).joined(separator: "\r\n") == text)
        #expect(ids(found[2]) == [0, 1])
        #expect(found[2].blocks.map(\.lines) == [100, 52])
        #expect(found[2].blocks[1].text.hasSuffix("a\r\nb"))
    }

    @Test func anotherOutputReplacesEveryBlock() {
        let found = blocks(lines(0..<250), lines(1_000..<1_250))
        #expect(Set(ids(found[0])).isDisjoint(with: ids(found[1])))
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == lines(1_000..<1_250))
    }

    @Test func aCutBeforeALineLikeTheFirstLeavesNoGap() {
        let found = blocks("----\n" + lines(0..<130) + "----\n" + lines(130..<350), "----\n" + lines(130..<360))
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == lines(99..<130) + "----\n" + lines(130..<360))
        #expect(found[1].blocks[..<2] == found[0].blocks[1..<3])
    }

    @Test func linesTakenOutOfAWholeOutputAreGone() {
        for (before, after) in [("building\nerror\n", "error\nfixed\n"), ("a\nb\nc\nd\n", "a\nc\nd\ne\n")] {
            #expect(blocks(before, after, isCut: false)[1].blocks.map(\.text) == [after])
        }
    }

    @Test func repeatedLinesAreShownAsTheyAre() {
        let same = String(repeating: "ok\n", count: 300)
        let found = blocks(same, same + "ok\n", String(repeating: "ok\n", count: 120) + "end")
        #expect(found[1].blocks.map(\.text).joined(separator: "\n") == same + "ok\n")
        #expect(found[2].blocks.map(\.text).joined(separator: "\n") == String(repeating: "ok\n", count: 120) + "end")
    }
}
