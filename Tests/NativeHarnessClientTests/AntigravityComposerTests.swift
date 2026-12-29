import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class AntigravityComposerTests: XCTestCase {
    private typealias Fixtures = ComposerUnificationFixtures

    private static let expectedConfirmation = ComposerPermissionSlot.Confirmation(
        title: L10n.string("Bypass permission checks?"),
        message: L10n.string("Antigravity will change files and run commands without asking."),
        confirm: L10n.string("Use bypass permissions"))

    func testEveryAntigravityPermissionMenuOffersTheSessionModesAndAsksBeforeTheBypass() throws {
        let attached = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI),
            providerCapabilities: Self.liveCapabilities(mode: "default"), providerUsage: nil, isAttached: true).permission)
        let newTask = try XCTUnwrap(ComposerSessionOptionsProjection.newTask(
            harness: .antigravityCLI, choice: nil, catalogs: Self.catalogs(modes: attached.selector?.choices ?? []),
            connection: nil, workspaceURL: nil).permission)
        for (name, slot) in [("attached", attached), ("new task", newTask)] {
            XCTAssertEqual(slot.selector?.choices.map(\.value), ["default", "accept-edits", "auto", "bypass"], name)
            XCTAssertEqual(slot.selector?.choices.map(\.name), [L10n.string("Default"), L10n.string("Accept edits"),
                                                                L10n.string("Auto"), L10n.string("Bypass permissions")], name)
            XCTAssertEqual(slot.confirmations, ["bypass": Self.expectedConfirmation], name)
            XCTAssertEqual(slot.apply.choice(id: "permissionMode", value: "auto"),
                           .providerOption(id: "permissionMode", value: "auto"), name)
            XCTAssertFalse(slot.isElevated, name)
        }
        let unlisted = try XCTUnwrap(ComposerSessionOptionsProjection.newTask(
            harness: .antigravityCLI, choice: nil, catalogs: Self.catalogs(), connection: nil, workspaceURL: nil).permission)
        XCTAssertEqual(unlisted.selector?.choices.map(\.value), ["default", "bypass"])
        let detached = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI, options: ["executionMode": "accept-edits"]),
            providerCapabilities: nil, providerUsage: nil, isAttached: false).permission)
        XCTAssertEqual(detached.selector?.choices.map(\.value), ["default", "accept-edits", "bypass"])
        XCTAssertEqual(detached.title, L10n.string("Accept edits"))
        XCTAssertEqual(detached.confirmations, ["bypass": Self.expectedConfirmation])
        let plan = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI, options: ["permissionMode": "plan"]),
            providerCapabilities: nil, providerUsage: nil, isAttached: false).permission)
        XCTAssertEqual(plan.selector?.choices.map(\.value), ["default", "plan", "bypass"])
        XCTAssertEqual(plan.title, L10n.string("Plan"))
        XCTAssertFalse(detached.canChoose)
        XCTAssertTrue(detached.preparesBeforeOpening)
        XCTAssertTrue(attached.canChoose)
        XCTAssertTrue(newTask.canChoose)

        let bypass = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI),
            providerCapabilities: Self.liveCapabilities(mode: "bypass"), providerUsage: nil, isAttached: true).permission)
        XCTAssertTrue(bypass.isElevated)
        XCTAssertEqual(bypass.title, L10n.string("Bypass permissions"))
        XCTAssertEqual(L10n.string("Antigravity will change files and run commands without asking.", languageCode: "ko"),
                       "Antigravity가 묻지 않고 파일을 바꾸고 명령을 실행합니다.")

        XCTAssertEqual(Array(ComposerSessionOptionsProjection.permissionConfirmations(for: .claudeCode).keys), ["bypassPermissions"])
        XCTAssertTrue(ComposerSessionOptionsProjection.permissionConfirmations(for: .cursorAgent).isEmpty)
        let modes = ProviderCapabilitySelector(
            id: "mode", name: "Mode", description: nil, category: "mode", currentValue: "ask",
            choices: [.init(value: "ask", name: "Ask", description: nil),
                      .init(value: "full", name: "Full access", description: nil)])
        XCTAssertEqual(Array(ComposerSessionOptionsProjection.permissionConfirmations(for: .openCode, selector: modes).keys),
                       ["full"])
    }

    func testTheHarnessSettingsSheetAsksBeforeTheAntigravityBypassToo() throws {
        let content = HarnessSettingsSheetProjection.providerContent(Self.liveCapabilities(mode: "default"), canBranch: false)
        let control = try XCTUnwrap(content.controls.first { $0.id == "option.permissionMode" })
        guard case let .selector(_, choices) = control.kind else { return XCTFail("The mode is a selector") }
        XCTAssertEqual(choices.map(\.id), ["default", "accept-edits", "auto", "bypass"])
        XCTAssertEqual(choices.last?.confirmation, Self.expectedConfirmation)
        XCTAssertTrue(choices.dropLast().allSatisfy { $0.confirmation == nil })
    }

    func testTheModelMenuIsTheFoldedListAndTheChosenModelsEfforts() throws {
        let menu = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI),
            providerCapabilities: Self.liveCapabilities(mode: "default"), providerUsage: nil, isAttached: true).model?.menu)
        XCTAssertEqual(menu.model?.choices.map(\.value), ["default", "gemini-3.8-flash", "claude-opus-4-6-thinking"])
        XCTAssertEqual(menu.effort?.choices.map(\.value), ["default", "low", "medium", "high"])
        XCTAssertEqual(menu.title, "Gemini 3.8 Flash · \(L10n.string("Low"))")
        XCTAssertTrue(menu.canChoose)

        let detached = try XCTUnwrap(ComposerSessionOptionsProjection.make(
            harness: .antigravityCLI, session: Fixtures.session(.antigravityCLI),
            providerCapabilities: ProviderCapabilityState(selectors: AntigravityDetachedSelectors.model(
                options: ["model": "gemini-3.8-flash", "reasoningEffort": "low"])),
            providerUsage: nil, isAttached: false).model?.menu)
        XCTAssertEqual(detached.model?.currentValue, "gemini-3.8-flash")
        XCTAssertEqual(detached.effort?.currentValue, "low")
        XCTAssertFalse(detached.canChoose)
        XCTAssertEqual(AntigravityDetachedSelectors.model(options: [:]).map(\.currentValue), ["default"])
    }

    func testTheNewTaskScreenStartsTheTaskOnTheChosenModelEffortAndMode() throws {
        let catalogs = Self.catalogs()
        let empty = try XCTUnwrap(ComposerSessionOptionsProjection.newTask(
            harness: .antigravityCLI, choice: nil, catalogs: Self.catalogs(models: []), connection: nil, workspaceURL: nil).model)
        XCTAssertFalse(empty.menu.canChoose, "Opening the menu reads the list first")

        var choice: NewTaskModelChoice? = nil
        func choose(_ id: String, _ value: String) {
            choice = NewTaskModelProjection.choosing(id, value: value, harness: .antigravityCLI, choice: choice,
                                                     catalogs: catalogs, connection: nil, workspaceURL: nil) ?? choice
        }
        choose("model", "gemini-3.8-flash")
        choose("reasoningEffort", "low")
        choose("permissionMode", "bypass")
        XCTAssertEqual(choice?.providerOptions(for: .antigravityCLI),
                       ["model": "gemini-3.8-flash", "reasoningEffort": "low", "permissionMode": "bypass"])
        let menu = try XCTUnwrap(ComposerSessionOptionsProjection.newTask(
            harness: .antigravityCLI, choice: choice, catalogs: catalogs, connection: nil, workspaceURL: nil).model?.menu)
        XCTAssertEqual(menu.effort?.currentValue, "low")
        choose("model", "claude-opus-4-6-thinking")
        XCTAssertNil(choice?.effort)
        XCTAssertNil(NewTaskModelProjection.choosing("reasoningEffort", value: "high", harness: .antigravityCLI,
                                                     choice: choice, catalogs: catalogs, connection: nil, workspaceURL: nil))
        XCTAssertNil(NewTaskModelProjection.choosing("permissionMode", value: "auto", harness: .antigravityCLI,
                                                     choice: choice, catalogs: catalogs, connection: nil, workspaceURL: nil))
        choose("permissionMode", "default")
        XCTAssertEqual(choice?.providerOptions(for: .antigravityCLI), ["model": "claude-opus-4-6-thinking"])
    }

    func testReviewRenders() throws {
        let directory = try WindowlessRender.directory("antigravity-qa")
        let entries = Self.streamedConversation()
        for appearance in WindowlessRender.Appearance.allCases {
            let drawing = try ConversationDrawing.draw(
                TaskConversationView(harness: .antigravityCLI, workspaceURL: Fixtures.workspace, entries: entries,
                                     sessionStatus: .ready, latestTurnIsComplete: true,
                                     actions: ConversationActions(chooseOption: { _, _ in }, answer: { _, _ in }))
                    .environment(\.transcriptWorkspaceURL, Fixtures.workspace),
                size: NSSize(width: 760, height: 900), appearance: appearance)
            try WindowlessRender.writePNG(drawing.capture.bitmap,
                                          to: directory.appending(path: "task-\(appearance.suffix).png"))
            XCTAssertTrue(drawing.elements.contains { $0.role == "AXGroup" && $0.label == L10n.string("You") })
        }

        for appearance in WindowlessRender.Appearance.allCases {
            let menu = ComposerProviderOptionMenu(selector: AntigravityPermissionMode.askingSelector(
                                                    current: "accept-edits", offered: Self.sessionModes),
                                                  isEnabled: true, onSelect: { _, _ in }, onDismiss: {})
                .frame(width: 264).environment(\.colorScheme, appearance.colorScheme)
            let image = try WindowlessRender.image(menu)
            let bitmap = NSBitmapImageRep(cgImage: image)
            XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 5, from: 10))
            try WindowlessRender.writePNG(bitmap, to: directory.appending(path: "permission-menu-\(appearance.suffix).png"))
        }

        var orange: [String: Int] = [:]
        for mode in ["default", "bypass"] {
            let captures = try WindowlessRender.hostedInBothAppearances("composer-\(mode)", in: directory,
                                                                        size: NSSize(width: 760, height: 150)) {
                PromptComposer(harness: .antigravityCLI, composerDraft: Fixtures.draft("Run the tests"),
                    providerSession: Fixtures.session(.antigravityCLI), providerCapabilities: Self.liveCapabilities(mode: mode),
                    providerUsage: nil, isProviderAttached: true, isRunning: false, actions: Fixtures.claudeActions)
                    .environment(\.colorScheme, $0.colorScheme)
                    .frame(width: 760, height: 150, alignment: .bottom)
                    .background(ParityTheme.canvas)
            }
            for (appearance, capture) in zip(WindowlessRender.Appearance.allCases, captures) {
                orange["\(mode)-\(appearance.suffix)"] = Self.orangePixels(in: capture.bitmap)
            }
        }
        for appearance in WindowlessRender.Appearance.allCases {
            XCTAssertEqual(orange["default-\(appearance.suffix)"], 0, appearance.suffix)
            XCTAssertGreaterThan(orange["bypass-\(appearance.suffix)"] ?? 0, 20, appearance.suffix)
        }
    }

    private static func streamedConversation() -> [TranscriptEntry] {
        var builder = TranscriptBuilder()
        builder.appendUser("Build the package.")
        builder.apply(.activityCompleted(HarnessActivity(id: "agy-review-2", kind: "run_command", title: "run command",
                                                         input: "swift build", output: "Build complete! (12.40s)")))
        builder.apply(.assistantMessageCompleted("The package builds."))
        builder.apply(.turnCompleted)
        builder.appendUser("Run its tests.")
        builder.apply(.activityCompleted(HarnessActivity(id: "agy-review-6", kind: "run_command", title: "run command",
                                                         outcome: .failed, input: "swift test",
                                                         output: "error: no tests found")))
        builder.apply(.assistantMessageCompleted("The package has no tests yet."))
        builder.apply(.turnCompleted)
        return builder.entries
    }

    private static func liveCapabilities(mode: String) -> ProviderCapabilityState {
        ProviderCapabilityState(selectors: [
            ProviderCapabilitySelector(id: "model", name: L10n.string("Model"), description: nil, category: "model",
                currentValue: "gemini-3.8-flash",
                choices: [.init(value: "default", name: L10n.string("Default"), description: nil),
                          .init(value: "gemini-3.8-flash", name: "Gemini 3.8 Flash", description: nil),
                          .init(value: "claude-opus-4-6-thinking", name: "Claude Opus 4.6 (Thinking)", description: nil)]),
            ProviderCapabilitySelector(id: "reasoningEffort", name: L10n.string("Reasoning effort"), description: nil,
                category: "thought_level", currentValue: "low",
                choices: [.init(value: "default", name: L10n.string("Default"), description: nil),
                          .init(value: "low", name: L10n.string("Low"), description: nil),
                          .init(value: "medium", name: L10n.string("Medium"), description: nil),
                          .init(value: "high", name: L10n.string("High"), description: nil)]),
            AntigravityPermissionMode.askingSelector(current: mode, offered: sessionModes),
            ProviderCapabilitySelector(id: "sandbox", name: L10n.string("Sandbox mode"), description: nil, category: "mode",
                currentValue: "default",
                choices: [.init(value: "default", name: L10n.string("Default"), description: nil),
                          .init(value: "enabled", name: L10n.string("Enabled"), description: nil)])
        ])
    }

    private static let sessionModes = [
        ProviderCapabilityChoice(value: "default", name: "Default", description: "Ask before edits and commands, per your permission settings."),
        ProviderCapabilityChoice(value: "accept-edits", name: "Accept edits", description: "Approve file edits in the workspace without asking."),
        ProviderCapabilityChoice(value: "auto", name: "Auto", description: "Approve edits and safe commands; ask before irreversible actions."),
        ProviderCapabilityChoice(value: "plan", name: "Plan", description: "Plan carefully before executing a task.")
    ]

    private static func catalogs(models: [HarnessModelOption]? = nil,
                                 modes: [ProviderCapabilityChoice] = []) -> HarnessModelCatalogStore {
        let store = HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
            claudeConfigDirectory: URL(filePath: "/tmp/antigravity-composer-none/claude"),
            codexHome: URL(filePath: "/tmp/antigravity-composer-none/codex"),
            codexYardletHome: URL(filePath: "/tmp/antigravity-composer-none/y")), environment: [:])
        store.recordAntigravity(models ?? [
            HarnessModelOption(value: "gemini-3.8-flash", name: "Gemini 3.8 Flash", effortLevels: ["low", "medium", "high"]),
            HarnessModelOption(value: "claude-opus-4-6-thinking", name: "Claude Opus 4.6 (Thinking)")
        ])
        store.recordAntigravityModes(modes)
        return store
    }

    private static func orangePixels(in bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let red = color.redComponent, green = color.greenComponent, blue = color.blueComponent
                if red > 0.6, red - blue > 0.4, red - green > 0.15 { count += 1 }
            }
        }
        return count
    }
}
