import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignRoomTests: XCTestCase {
    private let en: ConversationLineWording.Localize = { L10n.string($0, languageCode: "en") }

    override func setUp() async throws {
        NewDesign.isOn = true
        NewDesign.parts = Set(NewDesign.Part.allCases)
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func layout(_ width: CGFloat, info: Bool, panel: TaskWorkspacePreferences?,
                        keeps: Bool = false) -> NarrowWindowLayout {
        let room = NarrowWindowLayout.room(windowWidth: width, sidebarWidth: 245, windowHeight: 900,
                                           wantsInfo: info, panel: panel)
        return NarrowWindowLayout.resolve(room, wantsSidebar: true, keepsSidebar: keeps)
    }

    func testAWiderWindowNeverTakesTheSidebarAway() {
        for info in [false, true] {
            for panel in [nil, TaskWorkspacePreferences()] {
                let widths = stride(from: CGFloat(600), through: 2400, by: 4)
                let shown = widths.map { layout($0, info: info, panel: panel).showsSidebar }
                XCTAssertEqual(shown.first, false)
                XCTAssertEqual(shown.last, true)
                XCTAssertEqual(zip(shown, shown.dropFirst()).count { $0 != $1 }, 1, "info \(info), panel \(panel != nil)")
            }
        }
    }

    func testTheSidebarStaysWhenThePersonOpenedItAgainAndIsNotSaidToHideWhenItWasClosed() {
        let hidden = layout(700, info: true, panel: nil)
        XCTAssertTrue(hidden.hidesSidebarForRoom)
        XCTAssertTrue(layout(700, info: true, panel: nil, keeps: true).showsSidebar)
        let room = NarrowWindowLayout.Room(windowWidth: 700, sidebarWidth: 245)
        XCTAssertFalse(NarrowWindowLayout.resolve(room, wantsSidebar: false).hidesSidebarForRoom)
        let unmeasured = NarrowWindowLayout.Room(windowWidth: 0, sidebarWidth: 245, infoWidth: 288)
        XCTAssertTrue(NarrowWindowLayout.resolve(unmeasured, wantsSidebar: true).showsSidebar)
    }

    func testThePanelNeverSqueezesTheConversationBesideIt() {
        for width in stride(from: CGFloat(500), through: 2400, by: 20) {
            for ratio in [nil, 0, 0.5, 1] as [Double?] {
                let room = SidePanelRoom(areaWidth: width, windowHeight: 900,
                                         preferences: TaskWorkspacePreferences(panelWidthRatio: ratio), keepsRail: false)
                guard room.placement == .beside else {
                    XCTAssertTrue(room.placement.floats, "\(width)")
                    continue
                }
                XCTAssertGreaterThanOrEqual(room.conversationWidth, NarrowWindowLayout.conversationMinimum, "\(width)")
                XCTAssertGreaterThanOrEqual(room.panelWidth, SidePanelWidth.minimum, "\(width)")
            }
        }
    }

    func testTheInfoRailLeavesTheConversationItsRoom() {
        for panelOpen in [false, true] {
            let least = (500...1200).first { SessionRailPlacement.fits(sessionWidth: CGFloat($0), panelOpen: panelOpen) }
            XCTAssertEqual(least.map { CGFloat($0) - SessionRailPlacement.width }, NarrowWindowLayout.conversationMinimum)
        }
    }

    private func content(_ harness: HarnessKind) -> SessionRailContent {
        var content = SessionRailContent(environment: .init(
            folderName: "shop", folderURL: nil, additionalRoots: [],
            instructionSources: TaskInstructionSources(origin: .detected, paths: []), harness: harness))
        content.connectors = ComposerConnectorList(rows: [
            .init(id: "a", name: "Linear", state: .connected, toolCount: 12, source: .yardlet),
        ])
        return content
    }

    func testTheInfoRailShowsOnlyGroupsWithSomethingInThem() {
        XCTAssertEqual(content(.cursorAgent).infoGroups(SessionRailPreferences()), [.work, .harness])
        var claude = content(.claudeCode)
        XCTAssertEqual(claude.infoGroups(SessionRailPreferences()), [.work, .harness])
        claude.usage = SessionRailAccount(name: "Work", windows: [
            AccountLimitWindow(id: "w", name: "Weekly", remainingPercent: nil, resetsAt: nil, evidence: .exactQuota),
        ])
        XCTAssertTrue(claude.infoUsage.limits.isEmpty)
        claude.usage?.windows.append(
            AccountLimitWindow(id: "5h", name: "5 hours", remainingPercent: 64, resetsAt: nil, evidence: .exactQuota))
        XCTAssertEqual(claude.infoGroups(SessionRailPreferences()), [.work, .harness])
        XCTAssertEqual(claude.infoUsage.limits.map(\.name), ["5 hours"])
        XCTAssertEqual(claude.infoUsage.limits.first?.fraction ?? 0, 0.64, accuracy: 0.001)
    }

    func testAGroupIsHiddenOnlyWhenAllItsCardsAre() {
        let content = content(.claudeCode)
        var preferences = SessionRailPreferences()
        let kinds = SessionRailInfoGroup.harness.kinds
        for kind in kinds.dropLast() { preferences.setHidden(kind, true) }
        XCTAssertTrue(content.infoGroups(preferences).contains(.harness))
        preferences.setHidden(kinds[kinds.count - 1], true)
        XCTAssertFalse(content.infoGroups(preferences).contains(.harness))
    }

    private func tool(_ id: String, _ kind: String) -> ConversationItem {
        ConversationItem(id: id, kind: .tool(ConversationTool(kind: .activity(kind), name: "")), phase: .completed,
                         source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    func testAHarnessThatOnlyReportsToolsDoesNotClaimWhatWasRead() {
        let work = [tool("1", "read"), tool("2", "execute"), tool("3", "read")]
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .openCode, localize: en), "Used 3 tools")
        NewDesign.isOn = false
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .openCode, localize: en), "Read 2 files, used a tool")
    }

    func testAStoppedToolSaysThatItStoppedAndStillWhatItWas() {
        func words(_ phase: ConversationItemPhase) -> ConversationLineWords {
            ConversationLineWording.tool(ConversationTool(kind: .activity("execute"), name: "swift test"), phase: phase,
                                         harness: .openCode, workspaceURL: nil, localize: en)
        }
        XCTAssertEqual(words(.stopped).verb, "Stopped")
        XCTAssertTrue(words(.stopped).text.contains("swift test"))
        XCTAssertNotEqual(words(.completed).verb, "Stopped")
    }

    func testTheNewThemesAreOfferedOnlyWithTheNewDesignAndAKeptChoiceComesBack() {
        let kept = ColorTheme(preset: .moss), data = try? JSONEncoder().encode(kept)
        XCTAssertTrue(Set(YardletAccentPreference.newDesignCases).isSubset(of: Set(YardletAccentPreference.allCases)))
        XCTAssertEqual(ColorTheme.read(data, legacy: .system).preset, .moss)
        NewDesign.isOn = false
        XCTAssertTrue(Set(YardletAccentPreference.newDesignCases).isDisjoint(with: YardletAccentPreference.allCases))
        XCTAssertEqual(ColorTheme.read(data, legacy: .system).preset, .system)
        NewDesign.isOn = true
        XCTAssertEqual(ColorTheme.read(data, legacy: .system).preset, .moss)
    }

    func testWhatThePersonReopenedStaysUntilThereIsRoomAgain() {
        func keeps(_ before: Bool, _ step: NarrowWindowLayout.SidebarStep, crowds: Bool) -> Bool {
            NarrowWindowLayout.keepsSidebar(before, after: step, crowds: crowds)
        }
        XCTAssertTrue(keeps(false, .toggled(shows: true), crowds: true))
        XCTAssertFalse(keeps(true, .toggled(shows: false), crowds: true))
        XCTAssertFalse(keeps(true, .toggled(shows: true), crowds: false))
        XCTAssertTrue(keeps(false, .revealed, crowds: true))
        XCTAssertFalse(keeps(false, .revealed, crowds: false))
        XCTAssertTrue(keeps(true, .revealed, crowds: false))
        XCTAssertTrue(keeps(true, .roomChanged, crowds: true))
        XCTAssertFalse(keeps(false, .roomChanged, crowds: true))
        XCTAssertFalse(keeps(true, .roomChanged, crowds: false))
    }
}
