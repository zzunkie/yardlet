import XCTest
@testable import NativeHarnessClient

final class WindowsListRowStepsTests: XCTestCase {
    private func grown(_ steps: inout ListRowSteps, _ rows: [Int], made: Set<Int> = [], atOnce: Int = 15) -> [[Int]] {
        var made = made, passes: [[Int]] = []
        repeat {
            passes.append(steps.pass(rows, made: made, atOnce: atOnce))
            made = Set(passes[passes.count - 1])
        } while made.count < rows.count
        return passes
    }

    func testAThousandRowsAreShownInStepsAndMadeAFewAtATime() {
        var steps = ListRowSteps()
        XCTAssertTrue(steps.hidesSome(of: 1_000))
        XCTAssertFalse(steps.hidesSome(of: 60))
        XCTAssertEqual(grown(&steps, Array(0..<steps.limit)).map(\.count), [15, 30, 45, 60])
        steps.showMore()
        XCTAssertEqual(steps.limit, 120)
        let next = grown(&steps, Array(0..<120), made: Set(0..<60))
        XCTAssertEqual(next.map(\.count), [75, 90, 105, 120])
        XCTAssertEqual(next.first, Array(0..<75))
    }

    func testAFewRowsAreMadeAtOnce() {
        var steps = ListRowSteps()
        XCTAssertEqual(steps.pass(Array(0..<15), made: [], atOnce: 15), Array(0..<15))
        XCTAssertEqual(steps.pass([], made: [1], atOnce: 15), [])
    }

    func testARowThatIsListedTwiceEndsTheSteps() {
        let rows = Array(0..<20) + [3, 7]
        var steps = ListRowSteps(), made: Set<Int> = [], passes = 0
        while !ListRowSteps.holdsAll(rows, made: made), passes < 10 {
            made = Set(steps.pass(rows, made: made, atOnce: 15))
            passes += 1
        }
        XCTAssertEqual(passes, 2)
        XCTAssertEqual(made.count, 20)
    }

    func testWhatIsMadeStaysWhenNewRowsComeInAbove() {
        var steps = ListRowSteps()
        let rows = Array(100..<120) + Array(0..<200)
        steps.keep(Set(0..<60), in: rows)
        XCTAssertEqual(steps.limit, 80)
        let first = steps.pass(Array(rows.prefix(steps.limit)), made: Set(0..<60), atOnce: 15)
        XCTAssertEqual(first, Array(100..<115) + Array(0..<60))
    }

    func testARowThatWentFarDownDoesNotBringAllRowsAboveIt() {
        var steps = ListRowSteps()
        let rows = Array(1..<500) + [0]
        steps.keepNearby(Set(0..<60), chosen: 0, in: rows)
        XCTAssertEqual(steps.limit, 60)
        steps.keepNearby(Set(0..<60), chosen: 110, in: rows)
        XCTAssertEqual(steps.limit, 110)
        steps.keepNearby([], chosen: 165, in: rows)
        XCTAssertEqual(steps.limit, 165)
        steps.keepNearby([], chosen: 300, in: rows)
        XCTAssertEqual(steps.limit, 165)
    }

    func testAChosenRowIsReached() {
        var steps = ListRowSteps()
        steps.keep([], chosen: 130, in: Array(0..<200))
        XCTAssertEqual(steps.limit, 131)
        steps.keep([], chosen: 500, in: Array(0..<200))
        steps.keep([], chosen: 3, in: Array(0..<200))
        XCTAssertEqual(steps.limit, 131)
    }

    func testTheEndIsMadeFirstWhenItIsAskedFor() {
        var steps = ListRowSteps()
        steps.reachEnd(of: 200)
        XCTAssertFalse(steps.hidesSome(of: 200))
        XCTAssertEqual(steps.pass(Array(0..<200), made: Set(0..<60), atOnce: 15), Array(0..<60) + Array(185..<200))
        XCTAssertEqual(grown(&steps, Array(0..<200), made: Set(0..<60)).last, Array(0..<200))
        XCTAssertFalse(steps.startsAtEnd)
    }

    func testTheRowsAroundTheChosenOneAreMadeFirst() {
        let rows = ListRowSteps.nearest(to: 50, of: 80)
        XCTAssertEqual(rows.prefix(5), [50, 49, 51, 48, 52])
        XCTAssertEqual(Set(ListRowSteps.pass(rows, made: [], atOnce: 20)), Set(40..<60))
        XCTAssertEqual(rows.sorted(), Array(0..<80))
        XCTAssertEqual(ListRowSteps.nearest(to: 79, of: 80).prefix(20).min(), 60)
        XCTAssertEqual(ListRowSteps.nearest(to: nil, of: 30), Array(0..<30))
        XCTAssertEqual(ListRowSteps.nearest(to: 2, of: 0), [])
    }

    func testAnotherPageOnlyMakesItsOwnRows() {
        var steps = ListRowSteps()
        steps.reach(99)
        XCTAssertEqual(grown(&steps, Array(0..<100), made: Set(0..<50), atOnce: 25), [Array(0..<75), Array(0..<100)])
    }

    func testALongThreadIsMadeFromTheTop() {
        var steps = ListRowSteps()
        XCTAssertEqual(grown(&steps, Array(0..<100), atOnce: 20).map(\.count), [20, 40, 60, 80, 100])
        XCTAssertEqual(ListRowSteps.pass(Array(0..<20), made: [], atOnce: 20), Array(0..<20))
    }
}
