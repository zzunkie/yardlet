import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ModelPickerRenderTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    private struct Fixture {
        let harness: HarnessKind
        let menu: ComposerModelMenu?
        let taskMenu: ComposerModelMenu
        let usage: [AccountUsageMetric]
        let account: String
    }

    private static func selector(_ id: String, _ category: String, current: String,
                                 _ choices: [(String, String, String?)]) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(id: id, name: id == "fastMode" ? L10n.string("Fast") : id, description: nil,
                                   category: category, currentValue: current,
                                   choices: choices.map { ProviderCapabilityChoice(value: $0.0, name: $0.1, description: $0.2) })
    }

    private static func efforts(_ values: [String], current: String, id: String = "reasoningEffort") -> ProviderCapabilitySelector {
        selector(id, "thought_level", current: current, values.map { ($0, $0 == "default" ? L10n.string("Default") : CodexReasoningLabel.name($0), nil) })
    }

    private static let fast = selector("fastMode", "speed", current: "off", [("off", "Off", nil), ("on", "On", nil)])

    private static func limit(_ hours: Double?, days: Double?, used: Double) -> AccountUsageMetric {
        let label = hours.map { String(format: L10n.string("%.0f hour limit"), $0) }
            ?? String(format: L10n.string("%.0f day limit"), days ?? 7)
        return AccountUsageMetric(id: UUID().uuidString, label: label, usedFraction: used, detail: "", resetsAt: nil,
                                  evidence: .exactQuota)
    }

    private static let fixtures: [Fixture] = {
        let codexModels = selector("model", "model", current: "gpt-6.3-astra", [
            ("gpt-6.3-astra", "GPT-6.3 Astra", nil), ("gpt-6.2-sol", "GPT-6.2 Sol", nil), ("gpt-6.1-terra", "GPT-6.1 Terra", nil)])
        let codex = ComposerModelMenu(model: codexModels, effort: efforts(["low", "medium", "high", "xhigh"], current: "high"),
                                      speed: fast)
        let claudeModels = selector("model", "model", current: "opus", [
            ("fable", "Fable 5.2", "Most capable for the hardest problems"), ("opus", "Opus 5.6", "Best for most work"),
            ("sonnet", "Sonnet 5.6", "Fast everyday work"), ("haiku", "Haiku 5.5", "Fastest and lightest")])
        let claude = ComposerModelMenu(model: claudeModels,
                                       effort: efforts(["default", "low", "medium", "high", "xhigh", "max"], current: "xhigh",
                                                       id: "effort"), speed: fast)
        let geminiModels = selector("model", "model", current: "gemini-neon", [
            ("default", L10n.string("Default"), nil), ("gemini-carbon", "Gemini 4 Carbon", nil), ("gemini-neon", "Gemini 4 Neon", nil)])
        let gemini = ComposerModelMenu(model: geminiModels, effort: efforts(["default", "low", "medium", "high"], current: "medium"))
        let cursorModels = selector("model", "model", current: "auto", [("auto", "Auto", nil)] + (1...13).map {
            ("model-\($0)", ["Composer 3", "GPT-6.3 Astra", "Opus 5.6", "Sonnet 5.6", "Gemini 4 Neon", "Grok 5"][$0 % 6]
                + ($0 > 6 ? " Thinking" : ""), nil)
        })
        return [
            Fixture(harness: .codex, menu: codex, taskMenu: codex,
                    usage: [limit(5, days: nil, used: 0.12), limit(nil, days: 7, used: 0.41)], account: "person@example.com"),
            Fixture(harness: .claudeCode, menu: claude, taskMenu: claude,
                    usage: [limit(5, days: nil, used: 0.35), limit(nil, days: 7, used: 0.84)], account: "work@example.com"),
            Fixture(harness: .antigravityCLI, menu: gemini, taskMenu: gemini,
                    usage: [limit(nil, days: 7, used: 0.22)], account: "person@example.test"),
            Fixture(harness: .cursorAgent, menu: nil, taskMenu: ComposerModelMenu(model: cursorModels), usage: [],
                    account: "Cursor"),
        ]
    }()

    private static let recents = [
        ModelPickerCombination(harness: .codex, model: "gpt-6.3-astra", effort: "high"),
        ModelPickerCombination(harness: .claudeCode, model: "opus", effort: "high"),
        ModelPickerCombination(harness: .antigravityCLI, model: "gemini-neon", effort: "medium"),
    ]

    private static func modelName(_ harness: HarnessKind, _ value: String) -> String? {
        fixtures.first { $0.harness == harness }?.taskMenu.model?.choices.first { $0.value == value }?.name
    }

    private func accounts() -> ProviderConnectionStore {
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        store.publishDefaults(Self.fixtures.map { fixture in
            HarnessAccountSnapshot(id: fixture.harness.rawValue, harness: fixture.harness, providerID: nil, state: .signedIn,
                                   accountLabel: fixture.account, detail: "", credentialOwner: fixture.harness.displayName,
                                   checkedAt: Date(), usage: fixture.usage, canLogin: true, canLogout: false)
        })
        return store
    }

    private func source(_ fixture: Fixture, isNewTask: Bool, store: ProviderConnectionStore,
                        runtimes: RuntimeSelectionStore) -> ModelPickerSource {
        ModelPickerSource(
            harness: fixture.harness, isNewTask: isNewTask,
            harnesses: isNewTask ? Self.fixtures.map(\.harness) + [.openCode] : [],
            usage: { kind in Self.fixtures.first { $0.harness == kind }?.usage ?? [] },
            modelName: Self.modelName, chooseHarness: { _ in }, applyRecent: { _ in },
            manageHarnesses: isNewTask ? {} : nil,
            newTaskAccounts: isNewTask ? ModelPickerNewTaskAccounts(store: store, runtimeSelections: runtimes, onManage: {},
                                                                    onAdd: {}, onConnect: { _ in }) : nil)
    }

    private func rail(_ fixture: Fixture, store: ProviderConnectionStore, runtimes: RuntimeSelectionStore) throws -> SessionRailServices {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ModelPickerRender")))
        let session = SessionRecord(harness: fixture.harness, workspaceURL: URL(filePath: "/tmp"),
                                    runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Login delay fix")
        return SessionRailServices(
            window: SessionRailWindowState(), preferences: SessionRailPreferenceStore(defaults: defaults), projectName: "Yardlet",
            account: { SessionRailAccount(name: fixture.account) },
            accountMenu: TaskAccountSwitch.supports(fixture.harness)
                ? .local(session: session, store: store, runtimes: runtimes, choose: { _ in }, manage: {}) : nil)
    }

    private func write<Content: View>(_ content: Content, size: NSSize, name: String, to output: URL) throws {
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(
                content.frame(width: size.width, height: size.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
                    .environment(\._accessibilityReduceMotion, true),
                size: size, appearance: appearance, alpha: 0)
            defer { host.close() }
            host.settle(passes: 10)
            try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "\(name)-\(appearance.suffix).png"))
        }
    }

    func testThePickerDraws() throws {
        guard let output = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHOTS"].map({ URL(filePath: $0) }) else {
            throw XCTSkip("Set YARDLET_DESIGN_SHOTS to a folder to draw the model picker")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = ProcessInfo.processInfo.environment["YARDLET_SHOT_LANGUAGE"] ?? "en"
        let store = accounts()
        let runtimes = RuntimeSelectionStore(discoversRuntimes: false)
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        for fixture in Self.fixtures {
            for isNewTask in [true, false] {
                let menu = isNewTask ? fixture.menu : fixture.taskMenu
                let recents = isNewTask ? Self.recents : Self.recents.filter { $0.harness == fixture.harness }
                    + [ModelPickerCombination(harness: fixture.harness, model: menu?.model?.choices.last?.value ?? "", effort: nil)]
                let panel = ModelPickerPanel(source: source(fixture, isNewTask: isNewTask, store: store, runtimes: runtimes),
                                             menu: menu, onSetOption: { _, _ in }, shownRecents: recents)
                    .designFloating(22)
                    .environment(\.sessionRail, isNewTask ? nil : try rail(fixture, store: store, runtimes: runtimes))
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                try write(panel, size: NSSize(width: 700, height: 520),
                          name: "\(isNewTask ? "pick" : "pickt")-\(fixture.harness.rawValue)-\(language)", to: output)
            }
        }
        for fixture in Self.fixtures.prefix(2) {
            for (widthName, width) in [("normal", 360.0), ("narrow", 170.0), ("narrowest", 60.0)] {
                let chip = HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ComposerModelControl(menu: fixture.taskMenu, onPrepare: {}, onSetOption: { _, _ in },
                                         design: source(fixture, isNewTask: false, store: store, runtimes: runtimes))
                        .layoutPriority(1)
                }
                .padding(.horizontal, 10)
                try write(chip, size: NSSize(width: width, height: 48),
                          name: "chip-\(fixture.harness.rawValue)-\(widthName)-\(language)", to: output)
            }
        }
        NewDesign.isOn = false
        ThemeResolution.invalidate()
        for fixture in Self.fixtures.prefix(2) {
            let menu = fixture.taskMenu
            let legacy = HarnessIntelligencePicker(modelSelector: menu.model, reasoningSelector: menu.effort, isAttached: true,
                                                   onSetOption: { _, _ in }, onDismiss: {}, speedSelector: menu.speed,
                                                   opensModelList: false)
                .frame(width: 284)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            try write(legacy, size: NSSize(width: 340, height: 420), name: "off-\(fixture.harness.rawValue)-\(language)", to: output)
            let chip = HStack(spacing: 0) {
                Spacer(minLength: 0)
                ComposerModelControl(menu: menu, onPrepare: {}, onSetOption: { _, _ in })
            }
            .padding(.horizontal, 10)
            try write(chip, size: NSSize(width: 360, height: 48), name: "off-chip-\(fixture.harness.rawValue)-\(language)", to: output)
        }
    }
}
