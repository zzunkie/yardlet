import Foundation
import Testing
@testable import NativeHarnessClient

struct WindowsFoundMarksTests {
    private func found(_ total: Int) -> (Int) -> [NSRange] {
        { limit in (0..<min(total, limit)).map { NSRange(location: $0 * 2, length: 1) } }
    }

    @Test func fewMatchesAreAllMarked() {
        var marks = FoundMarks()
        let shown = marks.take(.block([0]), active: 2, of: found(5))
        #expect(shown.active == NSRange(location: 4, length: 1))
        #expect(shown.others.map(\.location) == [0, 2, 6, 8])
        #expect(marks.count == 5)
    }

    @Test func manyMatchesStopAtTheLimit() {
        var marks = FoundMarks()
        #expect(marks.take(.block([0]), active: nil, of: found(400)).others.count == 400)
        #expect(marks.take(.block([1]), active: nil, of: found(400)).others.count == FoundMarks.most - 400)
        #expect(marks.take(.block([2]), active: nil, of: found(400)).others.isEmpty)
        #expect(marks.count == FoundMarks.most)
    }

    @Test func theActiveMatchIsMarkedWhereverItIs() {
        var marks = FoundMarks()
        _ = marks.take(.block([0]), active: nil, of: found(9_000))
        for active in [0, 499, 4_000, 8_999] {
            let shown = marks.take(.block([1]), active: active, of: found(9_000))
            #expect(shown.active?.location == active * 2)
            #expect(shown.others.count < FoundMarks.most)
            #expect(shown.others.contains { abs($0.location - active * 2) == 2 })
        }
    }

    @Test func aTextDrawnAgainOrTakenAwayGivesItsRoomBack() {
        var marks = FoundMarks()
        _ = marks.take(.block([0]), active: nil, of: found(9_000))
        _ = marks.take(.block([0]), active: nil, of: found(3))
        #expect(marks.count == 3)
        marks.forget(.block([0]))
        #expect(marks.count == 0)
    }

    @Test func anActiveMatchThatIsGoneMarksNothingInItsPlace() {
        var marks = FoundMarks()
        let shown = marks.take(.block([0]), active: 7, of: found(3))
        #expect(shown.active == nil)
        #expect(shown.others.count == 3)
    }
}
