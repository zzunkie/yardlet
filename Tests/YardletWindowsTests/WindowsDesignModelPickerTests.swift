import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignModelPickerTests: XCTestCase {
    private func selector(_ id: String, current: String, _ values: [String]) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(id: id, name: id, description: nil, category: id, currentValue: current,
                                   choices: values.map {
            ProviderCapabilityChoice(value: $0, name: $0.capitalized, description: nil)
        })
    }

    private func menu(_ models: [String] = ["fable", "opus", "haiku"]) -> ComposerModelMenu {
        ComposerModelMenu(model: selector("model", current: "opus", models),
                          effort: selector("effort", current: "high", ["low", "high", "max"]))
    }

    private func layout(isNewTask: Bool = false, menu: ComposerModelMenu?, isLoading: Bool = false,
                        usage: [HarnessKind: [AccountUsageMetric]] = [:],
                        recents: [ModelPickerCombination] = []) -> ModelPickerLayout {
        ModelPickerLayout.make(harness: .claudeCode, isNewTask: isNewTask, menu: menu, isLoading: isLoading,
                               harnesses: [.codex, .claudeCode], usage: usage, recents: recents)
    }

    private func session(_ harness: HarnessKind, _ options: [String: String], minutesAgo: Double) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "C:/work/yardlet"),
                      runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Task",
                      updatedAt: Date(timeIntervalSinceReferenceDate: 800_000_000 - minutesAgo * 60), providerOptions: options)
    }

    func testOnlyANewTaskChoosesItsHarness() {
        XCTAssertFalse(layout(menu: menu()).showsHarnesses)
        let new = layout(isNewTask: true, menu: menu())
        XCTAssertEqual(new.harnesses.map(\.harness), [.codex, .claudeCode])
        XCTAssertEqual(new.harnesses.filter(\.isSelected).map(\.harness), [.claudeCode])
    }

    func testWithoutAListThePickerSaysWhatHappensInstead() {
        XCTAssertEqual(layout(menu: nil, isLoading: true).area, .loading)
        XCTAssertEqual(layout(isNewTask: true, menu: nil).area, .startsWithDefault)
        XCTAssertEqual(layout(menu: nil).area, .unavailable)
        XCTAssertFalse(layout(menu: nil).showsBottom)
        XCTAssertFalse(layout(menu: nil).showsSearch)
    }

    func testAnAccountNearItsLimitIsMarkedBeforeItIsChosen() {
        func warnings(_ used: Double) -> [Bool]? {
            let metric = AccountUsageMetric(id: "week", label: "Weekly", usedFraction: used, detail: "", resetsAt: nil,
                                            evidence: .exactQuota)
            return layout(isNewTask: true, menu: menu(), usage: [.claudeCode: [metric]])
                .harnesses.first(where: \.isSelected)?.limits.map(\.isWarning)
        }
        XCTAssertEqual(warnings(0.79), [false])
        XCTAssertEqual(warnings(0.8), [true])
    }

    func testTheArrowKeysStopAtTheEndsAndStartAtTheChosenRow() {
        let shown = layout(menu: menu())
        XCTAssertEqual(ModelPickerLayout.step(shown.models, by: -1), "fable")
        XCTAssertEqual(ModelPickerLayout.step(shown.models, by: 1), "haiku")
        XCTAssertNil(ModelPickerLayout.step(shown.models, from: "haiku", by: 1))
        XCTAssertNil(ModelPickerLayout.step(shown.models, from: "fable", by: -1))
        let found = shown.models(matching: "HAI")
        XCTAssertEqual(found.map(\.value), ["haiku"])
        XCTAssertEqual(ModelPickerLayout.step(shown.models, among: found, by: 1), "haiku")
        XCTAssertNil(ModelPickerLayout.step(shown.models, among: [], by: 1))
    }

    func testOnlyALongListIsSearched() {
        XCTAssertFalse(layout(menu: menu()).showsSearch)
        let long = layout(menu: menu((1...12).map { "model-\($0)" }))
        XCTAssertTrue(long.showsSearch)
        XCTAssertEqual(long.models(matching: "  ").count, 12)
        XCTAssertEqual(long.models(matching: " MODEL-12 ").map(\.value), ["model-12"])
    }

    func testRecentChoicesAreTheNewestOnesEachOnce() {
        let sessions = [
            session(.claudeCode, ["model": "fable", "effort": "max"], minutesAgo: 9),
            session(.claudeCode, ["model": "opus", "effort": "high"], minutesAgo: 1),
            session(.claudeCode, ["model": "default"], minutesAgo: 2),
            session(.antigravityCLI, ["model": "gemini-neon"], minutesAgo: 3),
            session(.claudeCode, ["model": "opus", "effort": "high"], minutesAgo: 4),
        ]
        let all = ModelPickerCombination.recent(from: sessions, harness: nil)
        XCTAssertEqual(all.map(\.model), ["opus", "gemini-neon", "fable"])
        XCTAssertEqual(layout(isNewTask: true, menu: menu(), recents: all).recents.count, 3)
        let task = layout(menu: menu(), recents: all)
        XCTAssertEqual(task.recents.map(\.modelName), ["Opus", "Fable"])
        XCTAssertEqual(task.recents.map(\.isCurrent), [true, false])
        XCTAssertTrue(layout(menu: menu(), recents: Array(all.prefix(2))).recents.isEmpty)
    }

    func testARecentChoiceSetsTheModelAndItsEffortTogether() {
        let recent = ModelPickerCombination(harness: .claudeCode, model: "fable", effort: "max")
        XCTAssertEqual(ModelPickerLayout.choices(applying: recent, menu: menu(), apply: .providerOption),
                       [.providerOption(id: "model", value: "fable"), .providerOption(id: "effort", value: "max")])
    }

    func testTheListIsAsHighAsItsRowsUpToItsLimit() {
        func height(_ layout: ModelPickerLayout, _ search: String = "", manages: Bool = false, scale: CGFloat = 1) -> CGFloat {
            layout.middleHeight(matching: search, managesHarnesses: manages, maximum: 320, scale: scale)
        }
        let task = layout(menu: menu()), new = layout(isNewTask: true, menu: menu())
        XCTAssertEqual(height(task), 130)
        XCTAssertEqual(height(task, "hai"), 54)
        XCTAssertEqual(height(task, scale: 2), 260)
        XCTAssertEqual(height(new, "hai"), 96)
        XCTAssertEqual(height(new, manages: true), 132)
        XCTAssertEqual(height(layout(menu: nil)), 92)
        XCTAssertEqual(height(layout(menu: menu((1...12).map { "model-\($0)" }))), 320)
    }

    func testARecentChoiceIsNotPromisedAnOptionKey() {
        let recents = ["opus", "fable"].map { ModelPickerCombination(harness: .claudeCode, model: $0) }
        XCTAssertEqual(layout(menu: menu(), recents: recents).recents.map(\.key), ["1", "2"])
    }
}
