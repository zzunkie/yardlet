import XCTest
@testable import NativeHarnessClient

@MainActor
final class ModelPickerLayoutTests: XCTestCase {
    private func selector(_ id: String, _ category: String, current: String,
                          _ choices: [(String, String, String?)]) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(id: id, name: id, description: nil, category: category, currentValue: current,
                                   choices: choices.map { ProviderCapabilityChoice(value: $0.0, name: $0.1, description: $0.2) })
    }

    private var claudeMenu: ComposerModelMenu {
        ComposerModelMenu(
            model: selector("model", "model", current: "opus", [("fable", "Fable 5.2", "Hardest problems"),
                                                               ("opus", "Opus 5.6", "Most work"), ("haiku", "Haiku 5.5", nil)]),
            effort: selector("effort", "thought_level", current: "xhigh",
                             [("low", "Low", nil), ("medium", "Medium", nil), ("high", "High", nil),
                              ("xhigh", "Extra high", nil), ("max", "Max", nil)]))
    }

    private func session(_ harness: HarnessKind, _ options: [String: String], minutesAgo: Double) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp"), runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
                      title: "Task", updatedAt: Date(timeIntervalSinceNow: -minutesAgo * 60), providerOptions: options)
    }

    func testAbsentSectionsAreLeftOutAndAnExistingTaskHasNoHarnessColumn() {
        let modelOnly = ComposerModelMenu(model: claudeMenu.model)
        let task = ModelPickerLayout.make(harness: .claudeCode, isNewTask: false, menu: modelOnly, isLoading: false,
                                          harnesses: [.codex, .claudeCode], usage: [:], recents: [])
        XCTAssertFalse(task.showsHarnesses)
        XCTAssertNil(task.effort)
        XCTAssertNil(task.speed)
        XCTAssertFalse(task.showsBottom)
        XCTAssertTrue(task.recents.isEmpty)
        XCTAssertEqual(task.models?.rows.map(\.name), ["Fable 5.2", "Opus 5.6", "Haiku 5.5"])
        XCTAssertEqual(task.models?.rows.map(\.detail), ["Hardest problems", "Most work", nil])

        let unknown = ModelPickerLayout.make(harness: .openCode, isNewTask: true, menu: nil, isLoading: false,
                                             harnesses: [.codex, .openCode], usage: [:], recents: [])
        XCTAssertEqual(unknown.area, .startsWithDefault)
        XCTAssertNil(unknown.models)
        XCTAssertFalse(unknown.showsBottom)
        XCTAssertEqual(unknown.harnesses.map(\.harness), [.codex, .openCode])
        XCTAssertEqual(unknown.harnesses.filter(\.isSelected).map(\.harness), [.openCode])
        XCTAssertEqual(ModelPickerLayout.make(harness: .openCode, isNewTask: false, menu: nil, isLoading: false,
                                              harnesses: [], usage: [:], recents: []).area, .unavailable)
    }

    func testEffortFollowsTheModelsOwnLevelsAndLimitsWarnAtTwentyPercentRemaining() {
        let usage = [HarnessKind.claudeCode: [
            AccountUsageMetric(id: "a", label: "Weekly", usedFraction: 0.84, detail: "", resetsAt: nil, evidence: .exactQuota)]]
        let layout = ModelPickerLayout.make(harness: .claudeCode, isNewTask: true, menu: claudeMenu, isLoading: false,
                                            harnesses: [.codex, .claudeCode], usage: usage, recents: [])
        XCTAssertEqual(layout.effort?.rows.map(\.name), ["Low", "Medium", "High", "Extra high", "Max"])
        XCTAssertEqual(layout.effort?.current, "xhigh")
        XCTAssertEqual(ModelPickerLayout.step(layout.effort, by: 1), "max")
        XCTAssertNil(ModelPickerLayout.step(layout.effort, by: 2))
        XCTAssertEqual(ModelPickerLayout.step(layout.models, by: -1), "fable")
        XCTAssertEqual(ModelPickerLayout.step(layout.models, from: "fable", by: 1), layout.models?.current)
        XCTAssertEqual(layout.harnesses.first { $0.harness == .codex }?.limits, [])
        XCTAssertEqual(layout.harnesses.first { $0.harness == .claudeCode }?.limits.map(\.isWarning), [true])
        XCTAssertEqual(layout.harnesses.first { $0.harness == .claudeCode }?.limits.map(\.remaining.percent), [16])
    }

    func testRecentsComeFromSessionsNewestFirstWithoutRepeats() throws {
        let codex = String(decoding: try JSONEncoder().encode(
            CodexModelSelection(model: "gpt-astra", reasoningEffort: "high", serviceTier: nil)), as: UTF8.self)
        let sessions = [
            session(.claudeCode, ["model": "opus", "effort": "xhigh"], minutesAgo: 1),
            session(.codex, [CodexModelSelection.storageKey: codex], minutesAgo: 2),
            session(.claudeCode, ["model": "opus", "effort": "xhigh"], minutesAgo: 3),
            session(.openCode, [:], minutesAgo: 4),
            session(.claudeCode, ["model": "fable", "effort": "max"], minutesAgo: 5),
            session(.antigravityCLI, ["model": "gemini-neon", "reasoningEffort": "medium"], minutesAgo: 6),
        ]
        let all = ModelPickerCombination.recent(from: sessions, harness: nil)
        XCTAssertEqual(all.map(\.model), ["opus", "gpt-astra", "fable"])
        XCTAssertEqual(all.map(\.effort), ["xhigh", "high", "max"])

        let claude = ModelPickerCombination.recent(from: sessions, harness: .claudeCode)
        let task = ModelPickerLayout.make(harness: .claudeCode, isNewTask: false, menu: claudeMenu, isLoading: false,
                                          harnesses: [], usage: [:], recents: claude)
        XCTAssertEqual(task.recents.map(\.modelName), ["Opus 5.6", "Fable 5.2"])
        XCTAssertEqual(task.recents.map(\.isCurrent), [true, false])
        XCTAssertEqual(task.recents.map(\.key), ["⌥1", "⌥2"])

        let lone = ModelPickerLayout.make(harness: .claudeCode, isNewTask: false, menu: claudeMenu, isLoading: false,
                                          harnesses: [], usage: [:], recents: Array(claude.prefix(1)) + [all[1]])
        XCTAssertTrue(lone.recents.isEmpty, "An existing task shows its own harness's recents only, and only two or more")
    }

    func testARecentSwitchesModelAndEffortTogether() {
        let combination = ModelPickerCombination(harness: .claudeCode, model: "fable", effort: "max")
        XCTAssertEqual(ModelPickerLayout.choices(applying: combination, menu: claudeMenu, apply: .providerOption),
                       [.providerOption(id: "model", value: "fable"), .providerOption(id: "effort", value: "max")])
        let codex = ModelPickerCombination(harness: .codex, model: "gpt-terra", effort: "low")
        XCTAssertEqual(ModelPickerLayout.choices(applying: codex, menu: ComposerModelMenu(), apply: .codexModel(CodexModelCatalog())),
                       [.codexModel(CodexModelSelection(model: "gpt-terra", reasoningEffort: "low", serviceTier: nil))])
    }
}
