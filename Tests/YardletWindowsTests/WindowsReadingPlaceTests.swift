import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsReadingPlaceTests: XCTestCase {
    private struct Spot: Equatable {
        let block: Int
        let share: Double
    }

    private struct View {
        var landsLate = false
        var tellsTwice = false
        var forgets = 0
    }

    private struct Page {
        var reading = ReadingPlace<Spot>()
        var view: View
        var width: Double
        var above: Double = 0
        var offset: Double = 0
        var blocks = 40
        var asked: Double?
        var byReader = 0
        let viewport = 700.0

        init(_ view: View = View(), width: Double) {
            self.view = view
            self.width = width
            offset = room
            _ = reading.stands(at: offset, of: room)
        }

        func height(_ block: Int) -> Double { 40 + 24 * (Double(700 + 37 * (block % 7)) / width).rounded(.up) }
        func top(_ block: Int) -> Double { above + (0..<block).reduce(0) { $0 + height($1) } }
        var room: Double { max(0, top(blocks) - viewport) }
        func place(_ spot: Spot) -> Double { top(spot.block) + spot.share * height(spot.block) }

        var spot: Spot {
            let block = (0..<blocks).last { top($0) <= offset } ?? 0
            return Spot(block: block, share: (offset - top(block)) / height(block))
        }

        mutating func ask(_ target: Double?) {
            guard let target else { return }
            if view.forgets > 0 {
                view.forgets -= 1
            } else {
                asked = target
            }
        }

        mutating func tell() {
            if reading.stands(at: offset, of: room, isMoving: false) { byReader += 1 }
            if !reading.isUnderway(at: offset, of: room) { reading.keeps(spot) }
        }

        mutating func land() {
            guard let target = asked else { return }
            asked = nil
            offset = min(target, room)
            tell()
            if view.tellsTwice { tell() }
        }

        mutating func read(to next: Double) {
            offset = min(next, room)
            tell()
        }

        mutating func resized() {
            if !view.landsLate { land() }
            offset = min(offset, room)
            if view.tellsTwice { tell() }
            if reading.stands(at: offset, of: room) { byReader += 1 }
            if let line = reading.line { ask(reading.holds(at: place(line), from: offset, of: room)) }
            if reading.isResting { ask(reading.goes(to: room, from: offset, of: room)) }
        }

        mutating func fit(_ widths: Double...) {
            for next in widths {
                reading.keeps(spot)
                reading.refits()
                width = next
                resized()
            }
            settle()
        }

        mutating func settle() {
            for _ in 0..<5 {
                land()
                if reading.stands(at: offset, of: room) { byReader += 1 }
                let target = reading.looks(at: offset, of: room, placeOf: place)
                ask(target)
                if target == nil { reading.keeps(spot) }
            }
            land()
            reading.quiets()
        }
    }

    private var views: [View] {
        [false, true].flatMap { late in
            [false, true].flatMap { twice in
                (0...3).map { View(landsLate: late, tellsTwice: twice, forgets: $0) }
            }
        }
    }

    func testTheLineBeingReadStaysThroughEveryRunOfWidths() {
        let runs: [[Double]] = [[330, 610], [610], [216, 496], [704, 330, 610, 671], [120, 704], [330, 704, 330]]
        for view in views {
            for run in runs {
                var page = Page(View(landsLate: view.landsLate, tellsTwice: view.tellsTwice), width: 704)
                page.read(to: 1_300)
                let before = page.place(page.spot) - page.offset, spot = page.spot
                page.view.forgets = view.forgets
                for next in run { page.fit(next) }
                XCTAssertEqual(page.place(spot) - page.offset, before, accuracy: 1.5, "\(view) \(run)")

                page.view.forgets = view.forgets
                switch run.count {
                case 1: page.fit(run[0])
                case 2: page.fit(run[0], run[1])
                case 3: page.fit(run[0], run[1], run[2])
                default: page.fit(run[0], run[1], run[2], run[3])
                }
                XCTAssertEqual(page.place(spot) - page.offset, before, accuracy: 1.5, "at once: \(view) \(run)")
                XCTAssertEqual(page.byReader, 1, "No move of the page was taken for the reader's: \(view) \(run)")
            }
        }
    }

    func testNoLineIsTakenWhileTheColumnIsStillChanging() {
        var reading = ReadingPlace<Int>()
        _ = reading.stands(at: 900, of: 2_000)
        XCTAssertTrue(reading.stands(at: 1_000, of: 2_000, isMoving: false))
        reading.keeps(nil)
        reading.refits()
        reading.keeps(7)
        XCTAssertNil(reading.line, "The line of a layout that only passes by isn't the one being read")
        XCTAssertNil(reading.looks(at: 1_000, of: 2_000) { Double($0) })
        reading.keeps(8)
        XCTAssertEqual(reading.line, 8)
    }

    func testContentThatGrowsAboveKeepsTheLineAndBelowMovesNothing() {
        for view in views {
            var page = Page(View(landsLate: view.landsLate, tellsTwice: view.tellsTwice), width: 610)
            page.read(to: 1_100)
            let spot = page.spot
            page.view.forgets = view.forgets
            page.above = 420
            page.resized()
            page.settle()
            XCTAssertEqual(page.offset, page.place(spot), accuracy: 1.5, "\(view)")
            let offset = page.offset
            page.blocks = 60
            page.resized()
            page.settle()
            XCTAssertEqual(page.offset, offset, "\(view)")
            XCTAssertFalse(page.reading.isResting)
            XCTAssertEqual(page.byReader, 1)
        }
    }

    func testAReaderAtTheEndStaysThere() {
        for view in views {
            var page = Page(view, width: 704)
            page.fit(330, 610)
            XCTAssertEqual(page.offset, page.room, accuracy: 0.5, "\(view)")
            page.view.forgets = view.forgets
            page.blocks = 55
            page.resized()
            page.settle()
            XCTAssertEqual(page.offset, page.room, accuracy: 0.5, "\(view)")
            XCTAssertTrue(page.reading.isResting)
        }
    }

    func testAMoveThatComesFromANewWidthDoesNotLeaveTheEnd() {
        var place = ReadingPlace<Int>()
        XCTAssertFalse(place.stands(at: 5_748, of: 5_748))
        XCTAssertEqual(place.goes(to: 17_492, from: 5_748, of: 17_492), 17_492)
        place.refits()
        XCTAssertFalse(place.stands(at: 5_308, of: 5_308))
        XCTAssertFalse(place.stands(at: 5_340, of: 8_204))
        XCTAssertTrue(place.isResting)
        XCTAssertEqual(place.looks(at: 5_340, of: 8_204) { _ in nil }, 8_204)
        place.quiets()
        XCTAssertTrue(place.stands(at: 5_300, of: 8_204))
        XCTAssertFalse(place.isResting)
    }

    func testAKeyPressedDuringANewWidthLeavesTheEndWithoutAMovement() {
        var place = ReadingPlace<Int>()
        XCTAssertFalse(place.stands(at: 5_748, of: 5_748))
        place.refits()
        place.readerActs()
        XCTAssertTrue(place.stands(at: 5_000, of: 5_748, isMoving: false))
        XCTAssertFalse(place.isResting)
    }

    func testAReaderWhoScrollsDuringANewWidthLeavesTheEnd() {
        var place = ReadingPlace<Int>()
        XCTAssertFalse(place.stands(at: 5_748, of: 5_748))
        place.refits()
        XCTAssertTrue(place.stands(at: 5_600, of: 5_748, isMoving: true))
        XCTAssertFalse(place.isResting)
    }

    func testAReaderCloseToTheEndIsNotTakenThereByAWiderColumn() {
        var page = Page(width: 330)
        page.read(to: page.room - 700)
        let spot = page.spot
        page.fit(704)
        XCTAssertFalse(page.reading.isResting)
        XCTAssertEqual(page.offset, page.place(spot), accuracy: 1.5)
        XCTAssertLessThan(page.offset, page.room - 60)
    }

    func testAReaderIsNeverPulledBack() {
        for view in views {
            var page = Page(view, width: 704)
            page.read(to: 1_000)
            page.fit(330, 610)
            for step in [40.0, -300, 3, 900] {
                let next = page.offset + step
                page.read(to: next)
                XCTAssertEqual(page.offset, next)
                page.blocks += 1
                page.resized()
                page.settle()
                XCTAssertEqual(page.offset, next, accuracy: 1, "\(view)")
            }
        }
    }

    func testAMoveOfTheReaderCountsWhileContentGrows() {
        var reading = ReadingPlace<Int>()
        XCTAssertNil(reading.goes(to: 1_000, from: 1_000, of: 1_000))
        XCTAssertTrue(reading.isResting)
        XCTAssertTrue(reading.stands(at: 880, of: 1_024, isMoving: true))
        XCTAssertFalse(reading.isResting, "New lines came in the same moment; the reader has left the end all the same")
    }

    func testAReaderLeavesTheEndSlowlyWhileContentGrows() {
        var reading = ReadingPlace<Int>()
        _ = reading.goes(to: 1_000, from: 1_000, of: 1_000)
        XCTAssertFalse(reading.yieldsEnd)
        for (offset, height) in [(990.0, 1_000.0), (975, 1_100), (960, 1_200)] {
            XCTAssertTrue(reading.stands(at: offset, of: height, isMoving: true))
            XCTAssertTrue(reading.yieldsEnd, "Following the end now would pull the page from under the reader")
        }
        XCTAssertTrue(reading.stands(at: 940, of: 1_300, isMoving: true))
        XCTAssertFalse(reading.isResting)
        XCTAssertFalse(reading.stands(at: 940, of: 1_300, isMoving: false))
        XCTAssertNil(reading.looks(at: 940, of: 1_300) { Double($0) })
    }

    func testAReaderWhoStaysCloseToTheEndFollowsWhatComesAfterTheMove() {
        var reading = ReadingPlace<Int>()
        _ = reading.goes(to: 1_000, from: 1_000, of: 1_000)
        XCTAssertTrue(reading.stands(at: 980, of: 1_000, isMoving: true))
        XCTAssertFalse(reading.stands(at: 980, of: 1_000, isMoving: false))
        XCTAssertFalse(reading.yieldsEnd)
        XCTAssertNil(reading.looks(at: 980, of: 1_000) { Double($0) }, "Nothing came, so nothing moves the page back")
        XCTAssertEqual(reading.looks(at: 980, of: 1_200) { Double($0) }, 1_200)
    }

    func testAFoldOpenedCloseToTheEndLeavesIt() {
        var reading = ReadingPlace<Int>()
        _ = reading.goes(to: 1_000, from: 1_000, of: 1_000)
        XCTAssertTrue(reading.stands(at: 980, of: 1_000, isMoving: false))
        reading.readerStands(at: 980, of: 1_400)
        XCTAssertFalse(reading.isResting)
    }

    func testASlowMoveOfTheReaderAddsUp() {
        var reading = ReadingPlace<Int>()
        _ = reading.goes(to: 1_000, from: 1_000, of: 1_000)
        XCTAssertFalse(reading.stands(at: 999.4, of: 1_000))
        XCTAssertFalse(reading.stands(at: 999.1, of: 1_000))
        XCTAssertTrue(reading.stands(at: 998.6, of: 1_000))
    }

    func testAScrollOfTheAppEndsWhereTheReaderStopsIt() {
        var reading = ReadingPlace<Int>()
        _ = reading.stands(at: 200, of: 3_000)
        XCTAssertEqual(reading.goes(to: 3_000, from: 200, of: 3_000, isAnimated: true), 3_000)
        XCTAssertFalse(reading.stands(at: 900, of: 3_000, isMoving: true))
        XCTAssertNil(reading.looks(at: 900, of: 3_000) { Double($0) })
        XCTAssertFalse(reading.stands(at: 1_400, of: 3_000, isMoving: false))
        XCTAssertTrue(reading.isUnderway(at: 1_400, of: 3_000))
        for _ in 0..<4 { XCTAssertNil(reading.looks(at: 1_400, of: 3_000) { Double($0) }) }
        XCTAssertFalse(reading.isResting, "It was stopped half way, so nothing takes the reader on to the end")
        XCTAssertFalse(reading.isUnderway(at: 1_400, of: 3_000))
        reading.keeps(3)
        XCTAssertEqual(reading.line, 3)
    }

    func testRowsThatComeBelowDuringAScrollOfTheAppLetItEnd() {
        var reading = ReadingPlace<Double>()
        reading.follows(end: false)
        _ = reading.stands(at: 200, of: 1_500)
        XCTAssertEqual(reading.goes(to: 1_200, from: 200, of: 1_500, isAnimated: true), 1_200)
        XCTAssertFalse(reading.stands(at: 700, of: 1_500, isMoving: true))
        XCTAssertFalse(reading.needsLine(at: 700, of: 2_400), "a line taken half way would end the scroll there")
        XCTAssertNil(reading.holds(at: 700, from: 700, of: 2_400))
        XCTAssertFalse(reading.stands(at: 1_200, of: 2_400, isMoving: false))
        XCTAssertTrue(reading.needsLine(at: 1_200, of: 2_400))
        reading.keeps(1_200)
        XCTAssertNil(reading.holds(at: 1_200, from: 1_200, of: 2_400))
        XCTAssertNotNil(reading.goes(to: 2_000, from: 1_200, of: 2_400, isAnimated: true))
        XCTAssertTrue(reading.stands(at: 1_100, of: 2_400, isMoving: true), "the reader's own move ends it")
        XCTAssertTrue(reading.needsLine(at: 1_100, of: 2_400))
    }

    func testALineIsTakenOnlyWhereTheAppsOwnMoveHasArrived() {
        var reading = ReadingPlace<Double>()
        _ = reading.stands(at: 100, of: 2_000)
        XCTAssertEqual(reading.goes(to: 900, from: 100, of: 2_000), 900)
        XCTAssertFalse(reading.needsLine(at: 100, of: 2_000), "a line taken before the move is applied would undo it")
        XCTAssertFalse(reading.stands(at: 900, of: 2_000, isMoving: false))
        XCTAssertTrue(reading.needsLine(at: 900, of: 2_000))
        _ = reading.goes(to: 1_500, from: 900, of: 2_000)
        XCTAssertFalse(reading.needsLine(at: 900, of: 2_000))
        reading.quiets()
        XCTAssertTrue(reading.needsLine(at: 900, of: 2_000), "a move that never came is forgotten")
    }

    func testAPageThatBecomesTooShortForItsLineRestsAtItsEnd() {
        var reading = ReadingPlace<Double>()
        _ = reading.stands(at: 0, of: 2_000)
        XCTAssertTrue(reading.stands(at: 800, of: 2_000, isMoving: false))
        reading.keeps(800)
        XCTAssertFalse(reading.stands(at: 500, of: 500), "The view had to move: nobody scrolled")
        XCTAssertFalse(reading.isResting)
        XCTAssertNil(reading.looks(at: 500, of: 500) { $0 })
        XCTAssertTrue(reading.isResting)
    }

    func testARefusedMoveIsAskedForAgainButNotForever() {
        var reading = ReadingPlace<Double>()
        _ = reading.stands(at: 0, of: 2_000)
        _ = reading.stands(at: 800, of: 2_000, isMoving: false)
        reading.keeps(800)
        XCTAssertEqual(reading.holds(at: 1_100, from: 800, of: 2_300), 1_100)
        reading.refused()
        var asked = 0
        for _ in 0..<20 where reading.looks(at: 800, of: 2_300, placeOf: { $0 + 300 }) != nil { asked += 1 }
        XCTAssertEqual(asked, 4)
    }

    func testAPageThatDoesNotFollowItsEndHoldsItsLineThereToo() {
        var reading = ReadingPlace<Double>(followsEnd: false)
        XCTAssertFalse(reading.isResting)
        reading.keeps(300)
        XCTAssertFalse(reading.stands(at: 0, of: 300))
        XCTAssertTrue(reading.stands(at: 300, of: 300, isMoving: false))
        reading.keeps(300)
        XCTAssertEqual(reading.line, 300)
        XCTAssertNil(reading.holds(at: 300, from: 300, of: 900), "Growth below the end moves nothing")
        XCTAssertEqual(reading.holds(at: 420, from: 300, of: 900), 420)
    }

    func testAPageThatEndsBeforeItsConversationNeverRestsAtItsEnd() {
        var reading = ReadingPlace<Spot>()
        reading.follows(end: false)
        _ = reading.goes(to: 500, from: 0, of: 500)
        XCTAssertFalse(reading.isResting)
        XCTAssertTrue(reading.needsLine)
        reading.keeps(Spot(block: 3, share: 0.5))
        XCTAssertNil(reading.looks(at: 500, of: 900) { _ in 500 }, "rows below move nothing")
        reading.follows(end: true)
        XCTAssertFalse(reading.isResting, "the end came nearer, the reader did not")
        XCTAssertNotNil(reading.line)
        _ = reading.goes(to: 900, from: 500, of: 900)
        XCTAssertTrue(reading.isResting)
    }

    func testARowThatHasNoPlaceYetIsNeverTheLineBeingRead() {
        func last(_ tops: [Double?], above line: Double) -> Int? {
            PlacedRows.last(of: tops.count, above: line) { tops[$0] }
        }
        XCTAssertEqual(last([24, nil], above: 48), 0, "a row was added below and is not placed yet")
        XCTAssertEqual(last([24, 441, nil, nil], above: 900), 1)
        XCTAssertEqual(last([nil, 24, 441], above: 48), 1)
        XCTAssertNil(last([nil, nil, nil], above: 48), "a page that was never laid out has no line")
        XCTAssertNil(last([], above: 48))
        XCTAssertNil(last([60, 441], above: 48))
    }

    func testTheRowAboveALineIsFoundWhicheverRowsHaveNoPlace() {
        for placed in 0..<(1 << 7) {
            let tops: [Double?] = (0..<7).map { placed & (1 << $0) == 0 ? nil : Double($0 * 100) }
            for line in stride(from: -50.0, through: 650, by: 100) {
                let wanted = tops.indices.last { tops[$0].map { $0 <= line } ?? false }
                XCTAssertEqual(PlacedRows.last(of: tops.count, above: line) { tops[$0] }, wanted, "\(tops) at \(line)")
            }
        }
    }
}
