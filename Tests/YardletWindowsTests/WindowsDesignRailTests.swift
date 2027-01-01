import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignRailTests: XCTestCase {
    private let task = UUID()

    override func setUp() async throws {
        NewDesign.isOn = true
        NewDesign.parts = [.rail]
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func reading(stopping: Set<String> = [],
                         _ change: (inout SessionRailContent) -> Void = { _ in }) -> RailFeed.Reading {
        let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        var content = SessionRailContent(environment: .init(
            folderName: "shop", folderURL: folder, additionalRoots: [],
            instructionSources: TaskInstructionSources(origin: .detected, paths: []), harness: .claudeCode))
        change(&content)
        return RailFeed.Reading(
            session: SessionRecord(id: task, harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder,
                                   title: "Badges", status: .running, createdAt: .distantPast, updatedAt: .distantPast),
            options: ComposerSessionOptions(harnessName: "Claude Code", input: HarnessComposerInputPolicy(harness: .claudeCode),
                                            submission: .providerInput),
            content: content, preferences: SessionRailPreferences(), isAttached: true, suggestionProgress: [:],
            stopping: stopping, modelNames: HarnessModelNames(harness: .claudeCode, threadModel: nil))
    }

    private func sections(_ content: SessionRailContent, _ folds: SessionRailFolds = SessionRailFolds()) -> [RailInfoSection] {
        content.infoGroups(SessionRailPreferences()).flatMap { RailInfoSection.shown(in: $0, of: content, folds: folds) }
    }

    func testTheCardAsksForMoreRoomThanTodaysRail() {
        XCTAssertEqual(SessionRailPlacement.width, 278)
        XCTAssertEqual(SessionRailPlacement.minimumAloneWidth, 748)
        XCTAssertEqual(SessionRailPlacement.minimumBesidePanelWidth, 838)
        XCTAssertFalse(SessionRailPlacement.fits(sessionWidth: 747, panelOpen: false))
        XCTAssertTrue(SessionRailPlacement.fits(sessionWidth: 748, panelOpen: false))
        XCTAssertFalse(SessionRailPlacement.fits(sessionWidth: 748, panelOpen: true))
        NewDesign.isOn = false
        XCTAssertEqual(SessionRailPlacement.width, 280)
        XCTAssertEqual(SessionRailPlacement.minimumAloneWidth, 611)
        XCTAssertEqual(SessionRailPlacement.minimumBesidePanelWidth, 840)
    }

    func testWantOfRoomHidesTheRailButKeepsWhatThePersonChose() {
        for chosen in [true, false] {
            let window = SessionRailWindowState(defaultShown: chosen)
            window.setFits(true, for: task)
            XCTAssertEqual(window.isInline(task), chosen)
            window.setFits(SessionRailPlacement.fits(sessionWidth: 700, panelOpen: false), for: task)
            XCTAssertFalse(window.isInline(task))
            XCTAssertFalse(window.isRaised(task))
            XCTAssertEqual(window.isShown(task), chosen)
            XCTAssertEqual(window.visibility.defaultShown, chosen)
            window.setFits(SessionRailPlacement.fits(sessionWidth: 760, panelOpen: false), for: task)
            XCTAssertEqual(window.isInline(task), chosen)
        }
    }

    func testThePlaceAndTheAgentAreAlwaysThere() {
        XCTAssertEqual(sections(reading().content), [.place, .account])
    }

    func testEveryPartHasItsPlaceInItsGroup() {
        let content = reading {
            $0.progress = .init(plan: ConversationPlan(explanation: nil, steps: [
                .init(id: "1", text: "Look", status: .inProgress)
            ]))
            $0.changes = .init(summary: GitChangeSummary(changedFiles: 2, additions: 3, deletions: 1))
            $0.usage = SessionRailAccount(name: "me", windows: [
                AccountLimitWindow(id: "5h", name: "5-hour", remainingPercent: 40, resetsAt: nil,
                                   evidence: .accountUsage)
            ], checkedAt: .distantPast)
        }.content
        XCTAssertEqual(sections(content), [.progress, .place, .changes, .account, .limits])
        let open = RailInfoSection.opening(.usage, true, in: SessionRailFolds())
        XCTAssertEqual(sections(content, open), [.progress, .place, .changes, .account, .limits, .usage])
    }

    func testOneDetailOpensAtATime() {
        var folds = RailInfoSection.opening(.connectors, true, in: SessionRailFolds())
        XCTAssertFalse(folds.isFolded(.connectors))
        folds = RailInfoSection.opening(.usage, true, in: folds)
        XCTAssertTrue(folds.isFolded(.connectors))
        XCTAssertFalse(folds.isFolded(.usage))
        XCTAssertTrue(RailInfoSection.opening(.usage, false, in: folds).isDefault)
    }

    func testOnlyThePartThatChangedIsDrawnAgain() {
        let before = reading()
        func changed(_ change: (inout SessionRailContent) -> Void) -> [RailInfoSection] {
            let after = reading(change)
            return RailInfoSection.allCases.filter { !$0.isSame(before, after) }
        }
        XCTAssertEqual(changed { _ in }, [])
        XCTAssertEqual(changed { $0.environment.branch = "main" }, [.place])
        XCTAssertEqual(changed { $0.isWorking = true }, [.progress])
        XCTAssertEqual(changed { $0.settings = .init(accountName: "me") }, [.account])
        XCTAssertEqual(changed { $0.changes = .init(summary: GitChangeSummary(changedFiles: 1, additions: 1, deletions: 0)) },
                       [.changes])
        XCTAssertFalse(RailInfoSection.running.isSame(before, reading(stopping: ["agent"])))
        XCTAssertTrue(RailInfoSection.account.isSame(before, reading(stopping: ["agent"])))
    }

    func testTheCardHasTheNumbersOfTheMac() {
        XCTAssertEqual([RailInfoFace.size, RailInfoFace.valueSize, RailInfoFace.least, RailInfoFace.gap], [14, 12, 32, 10])
        XCTAssertEqual([RailInfoCard.around.left, RailInfoCard.around.top, RailInfoCard.around.right,
                        RailInfoCard.around.bottom], [4, 12, 12, 12])
        XCTAssertEqual(RailInfoCard.shadow.edge, CardShadow.Look.Layer.none)
        XCTAssertEqual(RailInfoCard.shadow.soft, .init(light: 0.14, dark: 0.4, blur: 22, drop: 3))
    }
}
