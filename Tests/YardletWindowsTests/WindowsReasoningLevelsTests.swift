import XCTest
@testable import NativeHarnessClient

final class WindowsReasoningLevelsTests: XCTestCase {
    private func levels(_ values: [String]) -> ReasoningLevels {
        ReasoningLevels(ProviderCapabilitySelector(
            id: "effort", name: "Effort", description: nil, category: nil, currentValue: values.first ?? "",
            choices: values.map { ProviderCapabilityChoice(value: $0, name: $0.uppercased(), description: nil) }))
    }

    func testLevelsRunFromFasterToSmarterWithoutTheDefault() {
        let found = levels(["high", "Default", "low", "xhigh", "medium"])
        XCTAssertEqual(found.choices.map(\.value), ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(found.defaultChoice?.value, "Default")
    }

    func testUnknownLevelsKeepTheirOrder() {
        let found = levels(["quick", "low", "deep"])
        XCTAssertEqual(found.choices.map(\.value), ["quick", "low", "deep"])
        XCTAssertNil(found.defaultChoice)
    }

    func testSteppingStopsAtBothEnds() {
        let found = levels(["low", "medium", "high"])
        XCTAssertEqual(found.value(steppingFrom: "medium", by: 1), "high")
        XCTAssertEqual(found.value(steppingFrom: "high", by: 1), "high")
        XCTAssertEqual(found.value(steppingFrom: "low", by: -1), "low")
    }

    func testSteppingFromTheDefaultStartsAtTheNearerEnd() {
        let found = levels(["default", "low", "medium", "high"])
        XCTAssertEqual(found.value(steppingFrom: "default", by: 1), "low")
        XCTAssertEqual(found.value(steppingFrom: "default", by: -1), "high")
        XCTAssertNil(levels(["default"]).value(steppingFrom: "default", by: 1))
    }

    func testOnlyTheLastOfThreeOrMoreLevelsIsTheHighest() {
        XCTAssertTrue(levels(["low", "medium", "high"]).isHighest(2))
        XCTAssertFalse(levels(["low", "medium", "high"]).isHighest(1))
        XCTAssertFalse(levels(["low", "medium", "high"]).isHighest(nil))
        XCTAssertFalse(levels(["low", "high"]).isHighest(1))
    }

    func testTheListOfModelsComesFirstOnlyWhenAskedForOrAlone() {
        let page = IntelligencePickerPage.shown
        XCTAssertEqual(page(nil, false, true), .effort)
        XCTAssertEqual(page(nil, true, true), .models)
        XCTAssertEqual(page(.effort, true, true), .effort)
        XCTAssertEqual(page(.models, false, true), .models)
        XCTAssertEqual(page(.effort, false, false), .models)
    }

    func testAPlaceOnTheTrackBelongsToTheNearestStop() {
        let index = { (x: Double) in ReasoningLevels.nearest(x, inset: 8, step: 50, count: 4) }
        XCTAssertEqual([-20, 8, 32, 34, 158, 900].map(index), [0, 0, 0, 1, 3, 3])
        XCTAssertEqual(ReasoningLevels.nearest(90, inset: 8, step: 0, count: 1), 0)
    }
}
