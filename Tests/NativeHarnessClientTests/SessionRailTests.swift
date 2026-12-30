import Foundation
import SwiftUI
import XCTest
@testable import NativeHarnessClient
import YardletAgentTools

@MainActor
final class SessionRailTests: XCTestCase {
    private typealias Fixtures = ComposerUnificationFixtures

    func testTheDefaultOrderIsTheClaudeAppsAndEnvironmentCannotBeHidden() {
        var preferences = SessionRailPreferences()
        XCTAssertEqual(preferences.resolvedOrder, [
            .environment, .goal, .settings, .context, .usage, .connectors, .progress, .outputs, .changes, .servers,
            .suggestions, .agents, .backgroundTasks, .preview
        ])
        XCTAssertTrue(preferences.isDefault)
        preferences.setHidden(.environment, true)
        XCTAssertFalse(preferences.isHidden(.environment))
        preferences.setHidden(.usage, true)
        XCTAssertTrue(preferences.isHidden(.usage))
        XCTAssertFalse(preferences.isDefault)
        preferences.setHidden(.usage, false)
        XCTAssertTrue(preferences.isDefault)
        XCTAssertEqual(SessionRailCardKind.foldedByDefault, [.connectors, .context, .usage, .progress, .backgroundTasks])
    }

    func testAStoredOrderMissingACardGetsItInItsDefaultNeighbourhood() throws {
        let json = #"{"order":["changes","environment","backgroundTasks","settings"],"hidden":["usage","nonsense"]}"#
        let preferences = try JSONDecoder().decode(SessionRailPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(preferences.resolvedOrder, [
            .changes, .servers, .suggestions, .agents, .environment, .goal, .backgroundTasks, .preview, .settings, .context, .usage,
            .connectors, .progress, .outputs
        ])
        XCTAssertEqual(preferences.hidden, [.usage], "an unknown card is dropped")
        let round = try JSONDecoder().decode(SessionRailPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(round, preferences)
    }

    func testDraggingAndMovingReorderAmongTheCardsShown() {
        var preferences = SessionRailPreferences()
        preferences.move(.changes, before: .settings)
        XCTAssertEqual(Array(preferences.resolvedOrder.prefix(4)), [.environment, .goal, .changes, .settings])
        preferences.move(.environment, before: nil)
        XCTAssertEqual(preferences.resolvedOrder.last, .environment)
        preferences.reset()
        XCTAssertEqual(preferences.resolvedOrder, SessionRailCardKind.defaultOrder)

        let shown: [SessionRailCardKind] = [.environment, .settings, .changes, .backgroundTasks]
        preferences.move(.changes, by: -1, among: shown)
        XCTAssertLessThan(preferences.resolvedOrder.firstIndex(of: .changes)!, preferences.resolvedOrder.firstIndex(of: .settings)!)
        XCTAssertGreaterThan(preferences.resolvedOrder.firstIndex(of: .changes)!, preferences.resolvedOrder.firstIndex(of: .environment)!)
        preferences.reset()
        preferences.move(.settings, by: 1, among: shown)
        let order = preferences.resolvedOrder
        XCTAssertEqual(order.firstIndex(of: .settings)!, order.firstIndex(of: .changes)! + 1)
        let before = preferences
        preferences.move(.environment, by: -1, among: shown)
        preferences.move(.backgroundTasks, by: 1, among: shown)
        XCTAssertEqual(preferences, before)
    }

    func testPreferencesAreKeptInYardletsDefaultsAndTheDefaultLeavesNothing() throws {
        let suite = testDefaultsSuite("SessionRailTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SessionRailPreferenceStore(defaults: defaults)
        store.update { $0.setHidden(.connectors, true) }
        store.update { $0.move(.progress, before: .settings) }
        XCTAssertNotNil(defaults.data(forKey: SessionRailPreferenceStore.defaultsKey))
        let reopened = SessionRailPreferenceStore(defaults: defaults)
        XCTAssertEqual(reopened.preferences, store.preferences)
        XCTAssertTrue(reopened.preferences.isHidden(.connectors))
        reopened.update { $0.reset() }
        XCTAssertNil(defaults.data(forKey: SessionRailPreferenceStore.defaultsKey))
    }

    func testFoldsRecordOnlyWhatDiffersFromEachCardsDefault() throws {
        var folds = SessionRailFolds()
        XCTAssertTrue(folds.isFolded(.context))
        XCTAssertTrue(folds.isFolded(.backgroundTasks))
        XCTAssertFalse(folds.isFolded(.environment))
        XCTAssertFalse(folds.isFolded(.changes))
        folds.setFolded(.context, false)
        folds.setFolded(.changes, true)
        XCTAssertEqual(folds.opened, [.context])
        XCTAssertEqual(folds.folded, [.changes])
        folds.setFolded(.context, true)
        folds.setFolded(.changes, false)
        XCTAssertTrue(folds.isDefault)

        folds.setAll(folded: false)
        XCTAssertTrue(SessionRailCardKind.allCases.allSatisfy { !folds.isFolded($0) })
        folds.setAll(folded: true)
        XCTAssertTrue(SessionRailCardKind.allCases.allSatisfy { folds.isFolded($0) })
        let round = try JSONDecoder().decode(SessionRailFolds.self, from: JSONEncoder().encode(folds))
        XCTAssertEqual(round, folds)
    }

    func testFoldsAreKeptPerTaskWithItsPanelState() {
        let repository = InMemoryTaskWorkspaceRepository()
        let store = TaskWorkspaceStore(repository: repository)
        let first = UUID()
        let second = UUID()
        store.state(for: first).railFolds.setFolded(.usage, false)
        store.state(for: second).railFolds.setFolded(.settings, true)
        store.persistNow()
        XCTAssertEqual(repository.snapshots[first]?.railFolds?.opened, [.usage])
        XCTAssertEqual(repository.snapshots[second]?.railFolds?.folded, [.settings])
        let reopened = TaskWorkspaceStore(repository: repository)
        XCTAssertFalse(reopened.state(for: first).railFolds.isFolded(.usage))
        XCTAssertTrue(reopened.state(for: first).railFolds.isFolded(.context))
        XCTAssertTrue(reopened.state(for: second).railFolds.isFolded(.settings))

        reopened.state(for: second).railFolds = SessionRailFolds()
        reopened.persistNow()
        XCTAssertNil(repository.snapshots[second]?.railFolds)
        reopened.remove(for: first)
        XCTAssertNil(repository.snapshots[first])
    }

    func testTheToggleHidesAnInlineRailAndRaisesOneWithoutRoom() {
        let task = UUID()
        var visibility = SessionRailVisibility()
        var shown = visibility.defaultShown
        XCTAssertTrue(shown, "on by default, as the Claude app's")
        visibility.setFits(true, for: task, shown: shown)
        XCTAssertTrue(visibility.isInline(task, shown: shown))
        XCTAssertTrue(visibility.isOnScreen(task, shown: shown))

        visibility.toggle(for: task, shown: &shown)
        XCTAssertFalse(shown)
        XCTAssertFalse(visibility.defaultShown)
        XCTAssertFalse(visibility.isOnScreen(task, shown: shown))
        visibility.toggle(for: task, shown: &shown)
        XCTAssertTrue(visibility.isInline(task, shown: shown))
        XCTAssertFalse(visibility.isRaised(task, shown: shown))

        visibility.setFits(false, for: task, shown: shown)
        XCTAssertTrue(shown)
        XCTAssertFalse(visibility.isOnScreen(task, shown: shown))
        visibility.toggle(for: task, shown: &shown)
        XCTAssertTrue(visibility.isRaised(task, shown: shown))
        XCTAssertTrue(shown)
        visibility.toggle(for: task, shown: &shown)
        XCTAssertFalse(visibility.isRaised(task, shown: shown))
        XCTAssertTrue(shown)
        visibility.toggle(for: task, shown: &shown)
        visibility.dismissRaised()
        XCTAssertFalse(visibility.isOnScreen(task, shown: shown))

        visibility.toggle(for: task, shown: &shown)
        visibility.setFits(true, for: task, shown: shown)
        XCTAssertNil(visibility.raisedTaskID)
        XCTAssertTrue(visibility.isInline(task, shown: shown))

        var narrow = SessionRailVisibility(defaultShown: false)
        var narrowShown = false
        narrow.toggle(for: task, shown: &narrowShown)
        XCTAssertTrue(narrowShown)
        XCTAssertTrue(narrow.isRaised(task, shown: narrowShown))
        narrow.forget(task)
        XCTAssertFalse(narrow.isOnScreen(task, shown: narrowShown))
    }

    func testEachTaskKeepsItsOwnRailAcrossALaunch() {
        let repository = InMemoryTaskWorkspaceRepository()
        let store = TaskWorkspaceStore(repository: repository)
        let window = SessionRailWindowState(workspaces: store)
        let first = UUID(), second = UUID(), next = UUID()
        _ = store.state(for: first)
        _ = store.state(for: second)
        window.setFits(true, for: first)
        window.setFits(true, for: second)
        XCTAssertTrue(window.isOnScreen(first))
        XCTAssertTrue(window.isOnScreen(second))

        window.toggle(for: first)
        XCTAssertFalse(window.isOnScreen(first))
        XCTAssertTrue(window.isOnScreen(second))
        XCTAssertEqual(store.state(for: second).showsSessionRail, true)
        XCTAssertEqual(window.toggleTitle(for: second), L10n.string("Hide session rail"))

        _ = store.state(for: next)
        window.setFits(true, for: next)
        XCTAssertFalse(window.isOnScreen(next))
        window.toggle(for: next)
        XCTAssertTrue(window.isOnScreen(next))
        XCTAssertFalse(window.isOnScreen(first))
        window.toggle(for: second)
        XCTAssertFalse(window.isOnScreen(second))
        XCTAssertTrue(window.isOnScreen(next))

        store.persistNow()
        let relaunched = TaskWorkspaceStore(repository: repository)
        let restored = SessionRailWindowState(defaultShown: false, workspaces: relaunched)
        for id in [first, second, next] {
            _ = relaunched.state(for: id)
            restored.setFits(true, for: id)
        }
        XCTAssertFalse(restored.isShown(first))
        XCTAssertFalse(restored.isShown(second))
        XCTAssertTrue(restored.isShown(next))
        let saved = UUID()
        repository.save(TaskWorkspaceSnapshot(), for: saved)
        _ = relaunched.state(for: saved)
        XCTAssertNil(relaunched.state(for: saved).showsSessionRail)
        XCTAssertFalse(restored.isShown(saved))
    }

    func testATaskKeepsTheRailItWasLastSeenWithAcrossARelaunch() {
        let repository = InMemoryTaskWorkspaceRepository()
        let a = UUID(), b = UUID(), fresh = UUID()
        do {
            let store = TaskWorkspaceStore(repository: repository)
            let window = SessionRailWindowState(defaultShown: false, workspaces: store)
            _ = store.state(for: a)
            window.setFits(true, for: a)
            XCTAssertFalse(window.isOnScreen(a))
            XCTAssertEqual(store.state(for: a).showsSessionRail, false)
            store.persistNow()
        }

        let relaunched = TaskWorkspaceStore(repository: repository)
        let window = SessionRailWindowState(defaultShown: false, workspaces: relaunched)
        _ = relaunched.state(for: b)
        window.setFits(true, for: b)
        window.toggle(for: b)
        XCTAssertTrue(window.isOnScreen(b))
        _ = relaunched.state(for: a)
        window.setFits(true, for: a)
        XCTAssertFalse(window.isOnScreen(a))

        _ = relaunched.state(for: fresh)
        window.setFits(true, for: fresh)
        XCTAssertTrue(window.isOnScreen(fresh))
        XCTAssertEqual(relaunched.state(for: fresh).showsSessionRail, true)

        let other = TaskWorkspaceStore(repository: repository)
        let newWindow = SessionRailWindowState(defaultShown: nil, workspaces: other)
        newWindow.restoreWindowSwitch(true)
        _ = other.state(for: a)
        newWindow.setFits(true, for: a)
        XCTAssertFalse(newWindow.isOnScreen(a))
    }

    func testATaskShownBeforeTheWindowsSwitchKeepsTheRestoredOne() {
        let store = TaskWorkspaceStore()
        let window = SessionRailWindowState(defaultShown: nil, workspaces: store)
        let a = UUID(), b = UUID(), unvisited = UUID(), elsewhere = UUID()
        for id in [a, b, unvisited, elsewhere] { _ = store.state(for: id) }
        window.setFits(true, for: a)
        XCTAssertNil(store.state(for: a).showsSessionRail)

        window.restoreWindowSwitch(false)
        XCTAssertEqual(store.state(for: a).showsSessionRail, false)
        XCTAssertFalse(window.isOnScreen(a))
        window.restoreWindowSwitch(true)
        XCTAssertFalse(window.isShown(unvisited))

        window.setFits(true, for: b)
        window.toggle(for: b)
        XCTAssertNil(store.state(for: unvisited).showsSessionRail)
        window.keepOpenTasksSwitch { [unvisited] }
        XCTAssertEqual(store.state(for: unvisited).showsSessionRail, false)
        window.keepOpenTasksSwitch { XCTFail("the open tasks are read once"); return [] }

        XCTAssertTrue(window.isOnScreen(b))
        XCTAssertFalse(window.isShown(a))
        XCTAssertFalse(window.isShown(unvisited))
        XCTAssertNil(store.state(for: elsewhere).showsSessionRail)
        XCTAssertTrue(window.isShown(elsewhere))

        let early = SessionRailWindowState(defaultShown: nil, workspaces: store)
        let waiting = UUID()
        _ = store.state(for: waiting)
        early.keepOpenTasksSwitch { [waiting] }
        XCTAssertNil(store.state(for: waiting).showsSessionRail)
        early.restoreWindowSwitch(false)
        XCTAssertEqual(store.state(for: waiting).showsSessionRail, false)
    }

    func testTurningARailLeavesTheTasksOtherWindowsShowed() throws {
        let store = TaskWorkspaceStore()
        let one = SessionRailWindowState(defaultShown: true, workspaces: store)
        let two = SessionRailWindowState(defaultShown: false, workspaces: store)
        let first = UUID(), second = UUID(), unseen = UUID()
        for id in [first, second, unseen] { _ = store.state(for: id) }
        one.setFits(true, for: first)
        two.setFits(true, for: second)
        XCTAssertFalse(two.isOnScreen(second))

        one.toggle(for: first)
        XCTAssertEqual(store.state(for: first).showsSessionRail, false)
        XCTAssertEqual(store.state(for: second).showsSessionRail, false, "kept as the window that showed it showed it")
        XCTAssertFalse(two.isOnScreen(second))
        XCTAssertNil(store.state(for: unseen).showsSessionRail)
        XCTAssertNil(store.state(for: TaskWorkspaceStore.draftID).showsSessionRail)

        for value in [nil, true, false] as [Bool?] {
            let data = try JSONEncoder().encode(TaskWorkspaceSnapshot(showsSessionRail: value))
            XCTAssertEqual(try JSONDecoder().decode(TaskWorkspaceSnapshot.self, from: data).showsSessionRail, value)
        }
    }

    func testAnotherMacsWindowKeepsEachTasksRail() {
        let shell = RemoteHostShell()
        shell.noteRailShown("A")
        shell.noteRailShown("B")
        shell.setShowsRail(false, for: "B")
        XCTAssertTrue(shell.showsRail("A"))
        XCTAssertFalse(shell.showsRail("B"))
        XCTAssertFalse(shell.showsRail("C"), "a task shown next takes the switch last turned")
    }

    func testTheToggleTitleFollowsWhetherTheRailIsOnScreen() {
        let state = SessionRailWindowState()
        let task = UUID()
        state.setFits(true, for: task)
        XCTAssertEqual(state.toggleTitle(for: task), L10n.string("Hide session rail"))
        state.toggle(for: task)
        XCTAssertEqual(state.toggleTitle(for: task), L10n.string("Show session rail"))
        XCTAssertEqual(L10n.string("Show session rail", languageCode: "ko"), "세션 레일 보기")
        XCTAssertEqual(L10n.string("Hide session rail", languageCode: "ko"), "세션 레일 숨기기")
        XCTAssertEqual(MacShortcut.toggleSessionRail.defaultBinding().key, KeyEquivalent("i"))
        XCTAssertEqual(MacShortcut.toggleSessionRail.defaultBinding().modifiers, [.command, .control])
    }

    func testTheRailFitsFrom611AloneAndBesideASidePanelWhereTheConversationKeepsItsMinimum() {
        XCTAssertFalse(SessionRailPlacement.fits(sessionWidth: 610, panelOpen: false))
        XCTAssertTrue(SessionRailPlacement.fits(sessionWidth: 611, panelOpen: false))
        XCTAssertFalse(SessionRailPlacement.fits(sessionWidth: 839, panelOpen: true))
        XCTAssertTrue(SessionRailPlacement.fits(sessionWidth: 840, panelOpen: true))

        func metrics(width: CGFloat, trailing: Bool, expanded: Bool = false, rail: Bool = true) -> TaskWorkspaceMetrics {
            TaskWorkspaceMetrics.resolve(size: CGSize(width: width, height: 700), trailing: trailing, terminal: false,
                                         preferredWidth: 420, preferredHeight: 240, expanded: expanded, rail: rail)
        }
        XCTAssertFalse(metrics(width: 610, trailing: false).showsRail)
        let alone = metrics(width: 611, trailing: false)
        XCTAssertTrue(alone.showsRail)
        XCTAssertEqual(alone.railWidth, 280)
        XCTAssertEqual(alone.chatWidth, 331)
        XCTAssertFalse(metrics(width: 1265, trailing: true).showsRail)
        let beside = metrics(width: 1266, trailing: true)
        XCTAssertTrue(beside.showsRail)
        XCTAssertEqual(beside.chatWidth, 560)
        XCTAssertEqual(beside.trailingWidth, 420)
        XCTAssertEqual(beside.chatWidth + beside.railWidth + 6 + beside.trailingWidth, 1266)
        XCTAssertFalse(metrics(width: 800, trailing: true).railFits)
        XCTAssertFalse(metrics(width: 1600, trailing: true, expanded: true).showsRail)
        XCTAssertFalse(metrics(width: 1600, trailing: true, expanded: true).railFits)
        let off = metrics(width: 1000, trailing: false, rail: false)
        XCTAssertFalse(off.showsRail)
        XCTAssertTrue(off.railFits)
        XCTAssertEqual(off.chatWidth, 1000)
    }

    func testTheNextDesignHidesTheSidebarFirstAndFloatsWhatStillCrowdsTheConversation() {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        func room(_ width: CGFloat, info: Bool = false, panel: Bool = false) -> NarrowWindowLayout.Room {
            NarrowWindowLayout.Room(windowWidth: width, sidebarWidth: 245, infoWidth: info ? DesignMetrics.info : nil,
                                    panelWidth: panel ? 474 : nil)
        }
        XCTAssertTrue(NarrowWindowLayout.resolve(room(1200), wantsSidebar: true).showsSidebar)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(819), wantsSidebar: true).hidesSidebarForRoom)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(820), wantsSidebar: true).showsSidebar)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(992, info: true), wantsSidebar: true).hidesSidebarForRoom)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(993, info: true), wantsSidebar: true).showsSidebar)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(1466, info: true, panel: true), wantsSidebar: true).hidesSidebarForRoom)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(1467, info: true, panel: true), wantsSidebar: true).showsSidebar)
        XCTAssertTrue(NarrowWindowLayout.resolve(room(900, info: true), wantsSidebar: true, keepsSidebar: true).showsSidebar)
        func room(ratio: Double? = nil, width: Double = TaskWorkspaceSizes.defaultPanelWidth, info: Bool,
                  window: CGFloat) -> NarrowWindowLayout.Room {
            NarrowWindowLayout.room(windowWidth: window, sidebarWidth: 245, windowHeight: 900, wantsInfo: info,
                                    panel: TaskWorkspacePreferences(panelWidth: width, panelWidthRatio: ratio))
        }
        func crowds(_ room: NarrowWindowLayout.Room) -> Bool { NarrowWindowLayout.crowdsConversation(room) }
        for info in [true, false] {
            for window: CGFloat in [1400, 3200] {
                XCTAssertFalse(crowds(room(ratio: 1, info: info, window: window)), "\(window) \(info)")
                XCTAssertFalse(crowds(room(ratio: 0.75, info: info, window: window)), "\(window) \(info)")
                XCTAssertFalse(crowds(room(width: 1600, info: info, window: window)), "\(window) \(info)")
            }
            XCTAssertTrue(crowds(room(ratio: 1, info: info, window: 1040)), "\(info)")
        }
        XCTAssertNil(room(width: 602, info: true, window: 1600).infoWidth)
        XCTAssertEqual(room(width: 300, info: true, window: 1600).infoWidth, SessionRailPlacement.width)
        XCTAssertEqual(room(info: true, window: 1400).panelWidth, DesignMetrics.panel + SidePanelWidth.divider)
        XCTAssertTrue(crowds(room(info: true, window: 1466)))
        XCTAssertFalse(crowds(room(info: true, window: 1467)))
        XCTAssertTrue(crowds(room(info: false, window: 1188)))
        XCTAssertFalse(crowds(room(info: false, window: 1189)))
        let closed = NarrowWindowLayout.resolve(room(800), wantsSidebar: false)
        XCTAssertFalse(closed.showsSidebar)
        XCTAssertFalse(closed.hidesSidebarForRoom)
        XCTAssertFalse(NarrowWindowLayout.crowdsConversation(room(0, info: true)))

        func metrics(_ width: CGFloat, trailing: Bool) -> TaskWorkspaceMetrics {
            TaskWorkspaceMetrics.resolve(size: CGSize(width: width, height: 700), trailing: trailing, terminal: false,
                                         preferredWidth: DesignMetrics.panel, preferredHeight: 240, rail: true)
        }
        XCTAssertFalse(metrics(747, trailing: false).railFits)
        XCTAssertEqual(metrics(748, trailing: false).chatWidth, 470)
        let besideRail = metrics(1222, trailing: true)
        XCTAssertTrue(besideRail.showsRail)
        XCTAssertEqual(besideRail.chatWidth, 470)
        let withoutRail = metrics(1000, trailing: true)
        XCTAssertFalse(withoutRail.railFits)
        XCTAssertEqual(withoutRail.panelPlacement, .beside)
        XCTAssertEqual(withoutRail.trailingWidth, DesignMetrics.panel)
        XCTAssertGreaterThanOrEqual(withoutRail.chatWidth, 470)
        let floating = metrics(760, trailing: true)
        XCTAssertEqual(floating.panelPlacement, .over)
        XCTAssertEqual(floating.chatWidth, 470)
    }

    func testTheNextDesignsInfoGroupsShowOnlyWhatEachHarnessSends() throws {
        let entries = try Self.claudeEntries()
        let claudeOptions = ComposerSessionOptionsProjection.make(
            harness: .claudeCode, session: Fixtures.session(.claudeCode), providerCapabilities: Fixtures.claudeLiveCapabilities,
            providerUsage: Fixtures.providerUsage, entries: entries, isAttached: true)
        let connectors = ComposerConnectorList(rows: [
            .init(id: "a", name: "Linear", state: .connected, toolCount: 12, source: .yardlet)
        ])
        let account = SessionRailAccount(name: "me@example.com", windows: [
            AccountLimitWindow(id: "5h", name: "5 hour limit", remainingPercent: 64, resetsAt: nil, evidence: .exactQuota),
            AccountLimitWindow(id: "w", name: "Weekly", remainingPercent: nil, resetsAt: nil, evidence: .exactQuota)
        ])
        let claude = content(.claudeCode, options: claudeOptions, entries: entries, connectors: connectors, account: account,
                             git: SessionRailGitInfo(branch: "main", branchURL: nil,
                                                     changes: GitChangeSummary(changedFiles: 3, additions: 40, deletions: 2)))
        XCTAssertEqual(claude.infoGroups(SessionRailPreferences()), [.work, .running, .outputs, .harness])
        XCTAssertTrue(claude.switchesAccountMidTask)
        XCTAssertTrue(claude.showsConnectorsInfo)
        XCTAssertEqual(claude.infoUsage.context, SessionRailInfoUsage.Context(usedTokens: 120_000, fraction: 0.6))
        XCTAssertEqual(claude.infoUsage.limits.map(\.label), ["5 hour"])
        XCTAssertEqual(claude.infoUsage.tokens.map(\.label), [L10n.string("Last reported")])

        var preferences = SessionRailPreferences()
        preferences.setHidden(.agents, true)
        XCTAssertTrue(claude.infoGroups(preferences).contains(.running))
        preferences.setHidden(.backgroundTasks, true)
        XCTAssertFalse(claude.infoGroups(preferences).contains(.running))
        var reordered = SessionRailPreferences()
        reordered.move(.harness, by: -2, among: [.work, .running, .outputs, .harness])
        XCTAssertEqual(claude.infoGroups(reordered), [.work, .harness, .running, .outputs])
        reordered.setHidden(.harness, true)
        XCTAssertEqual(claude.infoGroups(reordered), [.work, .running, .outputs])
        reordered.setHidden(.work, true)
        XCTAssertTrue(claude.infoGroups(reordered).contains(.work))
        func snapshot(_ id: String, _ email: String, _ organization: String? = nil) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: id, harness: .claudeCode, providerID: nil, state: .signedIn, accountLabel: email,
                                   accountOrganization: organization, detail: "", credentialOwner: "Claude",
                                   checkedAt: .distantPast, usage: [], canLogin: false, canLogout: false)
        }
        func choices(_ added: [(String, String?)]) -> [AccountChoice] {
            let connections = added.indices.map {
                ProviderConnection(id: "c\($0)", name: "Claude Code account \($0 + 2)", harness: .claudeCode, providerID: nil,
                                   homePath: "/tmp/c\($0)", credentialSelector: nil)
            }
            return AccountChoiceProjection.choices(harnesses: [.claudeCode], connections: connections,
                defaults: [.claudeCode: snapshot("native", "jpark@example.com")],
                snapshots: Dictionary(uniqueKeysWithValues: added.indices.map { ("c\($0)", snapshot("c\($0)", added[$0].0, added[$0].1)) }))
        }
        let alone = choices([("dana@example.org", nil)])
        XCTAssertEqual(alone.map { SessionRailAccountLabel.label($0, among: alone) }, ["jpark", "dana"])
        let shared = choices([("jpark@example.org", "Acme")])
        XCTAssertEqual(shared.map { SessionRailAccountLabel.label($0, among: shared) }, ["jpark@example.com", "jpark@example.org"])
        let organizations = choices([("jpark@example.org", "Acme"), ("jpark@example.org", "Beta")])
        XCTAssertEqual(SessionRailAccountLabel.label(organizations[1], among: organizations), "jpark@example.org (Acme)")
        XCTAssertEqual(SessionRailAccountLabel.label(named: shared[1].fullTitle, among: shared), "jpark@example.org")
        XCTAssertEqual(SessionRailAccountLabel.label(named: "jpark@example.org", among: []), "jpark@example.org")

        let cursorOptions = ComposerSessionOptions(harnessName: "Cursor Agent",
                                                   input: HarnessComposerInputPolicy(harness: .cursorAgent),
                                                   submission: .providerInput)
        let cursor = content(.cursorAgent, options: cursorOptions, connectors: connectors,
                             account: SessionRailAccount(name: "me@example.com"))
        XCTAssertEqual(cursor.infoGroups(SessionRailPreferences()), [.work, .harness])
        XCTAssertFalse(cursor.showsConnectorsInfo)
        XCTAssertFalse(cursor.switchesAccountMidTask)
        var planOnly = cursor
        planOnly.settings = SessionRailContent.Settings(model: nil, mode: .planIndicator, permission: nil, accountName: nil)
        XCTAssertEqual(planOnly.infoGroups(SessionRailPreferences()), [.work, .harness])

        var openCodeOptions = ComposerSessionOptions(harnessName: "OpenCode", input: HarnessComposerInputPolicy(harness: .openCode),
                                                     submission: .providerInput)
        openCodeOptions.contextUsage = HarnessProtocolUsage(
            inputTokens: nil, cachedInputTokens: nil, outputTokens: nil, reasoningTokens: nil, totalCostUSD: nil,
            contextWindowTokens: nil, contextUsedTokens: 18_000, extensionValues: [:])
        let openCode = content(.openCode, options: openCodeOptions)
        XCTAssertEqual(openCode.infoGroups(SessionRailPreferences()), [.work, .harness])
        XCTAssertEqual(openCode.infoUsage.context, SessionRailInfoUsage.Context(usedTokens: 18_000, fraction: nil))
        XCTAssertTrue(openCode.infoUsage.limits.isEmpty)

        let codexOptions = ComposerSessionOptionsProjection.make(
            harness: .codex, session: Fixtures.session(.codex), codexCapabilities: CodexCapabilityState(),
            providerCapabilities: nil, providerUsage: nil, codexTokenUsage: Fixtures.codexTokenUsage, isAttached: true)
        XCTAssertEqual(content(.codex, options: codexOptions).infoUsage.tokens.map(\.label),
                       [L10n.string("Last turn"), L10n.string("Cumulative")])
    }

    private func content(
        _ harness: HarnessKind, options: ComposerSessionOptions, entries: [TranscriptEntry] = [],
        connectors: ComposerConnectorList? = nil, account: SessionRailAccount? = nil, codexPlan: CodexPlanState? = nil,
        git: SessionRailGitInfo? = nil, pullRequest: TaskPullRequest? = nil, session: SessionRecord? = nil
    ) -> SessionRailContent {
        SessionRailContent.make(
            session: session ?? Fixtures.session(harness), projectName: "composer-unify-project",
            instructionSources: TaskInstructionSources(origin: .detected, paths: []), git: git, options: options,
            connectors: connectors, account: account, entries: entries, codexPlan: codexPlan, pullRequest: pullRequest,
            pullRequestState: nil)
    }

    func testAClaudeCodeTaskFillsSettingsContextConnectorsProgressAndBackgroundTasks() throws {
        let entries = try Self.claudeEntries()
        let options = ComposerSessionOptionsProjection.make(
            harness: .claudeCode, session: Fixtures.session(.claudeCode), providerCapabilities: Fixtures.claudeLiveCapabilities,
            providerUsage: Fixtures.providerUsage, entries: entries, isAttached: true)
        let connectors = ComposerConnectorList(rows: [
            .init(id: "a", name: "Linear", state: .connected, toolCount: 12, source: .yardlet),
            .init(id: "b", name: "Notion", state: .needsAuthentication, toolCount: nil, source: .yardlet),
            .init(id: "c", name: "github", state: .connected, toolCount: 40, source: .session)
        ])
        let account = SessionRailAccount(name: "me@example.com", windows: [
            AccountLimitWindow(id: "5h", name: "5 hour limit", remainingPercent: 64, resetsAt: nil, evidence: .exactQuota),
            AccountLimitWindow(id: "7d", name: "7 day limit", remainingPercent: 80, resetsAt: nil, evidence: .exactQuota)
        ])
        let rail = content(.claudeCode, options: options, entries: entries, connectors: connectors, account: account,
                           git: SessionRailGitInfo(branch: "feature/rail", branchURL: nil,
                                                   changes: GitChangeSummary(changedFiles: 3, additions: 40, deletions: 2)))
        XCTAssertEqual(rail.cards(SessionRailPreferences()),
                       [.environment, .settings, .context, .usage, .connectors, .progress, .outputs, .changes,
                        .backgroundTasks])
        XCTAssertEqual(rail.rollup(.environment), L10n.string("Local"))
        XCTAssertEqual(rail.environment.branch, "feature/rail")
        XCTAssertEqual(rail.rollup(.context), "60%")
        XCTAssertEqual(rail.meter(.context) ?? 0, 0.6, accuracy: 0.001)
        XCTAssertEqual(rail.rollup(.usage), "5 hour \(L10n.format("%.0f%% remaining", 64.0)) · 7 day \(L10n.format("%.0f%% remaining", 80.0))")
        XCTAssertNil(rail.meter(.usage))
        let singleWindowAccount = SessionRailAccount(name: "me@example.com", windows: [
            AccountLimitWindow(id: "5h", name: "5 hour limit", remainingPercent: 64, resetsAt: nil, evidence: .exactQuota)
        ])
        let singleWindowRail = content(.claudeCode, options: options, entries: entries, connectors: connectors,
                                       account: singleWindowAccount)
        XCTAssertEqual(singleWindowRail.rollup(.usage), L10n.format("%.0f%% remaining", 64.0))
        XCTAssertEqual(singleWindowRail.meter(.usage) ?? 0, 0.64, accuracy: 0.001)
        XCTAssertEqual(SessionRailContent.shortWindowName("5시간 한도"), "5시간")
        XCTAssertEqual(SessionRailContent.shortWindowName("5h limit"), "5h")
        XCTAssertEqual(rail.rollup(.connectors), L10n.string("1 needs reconnection"))
        XCTAssertEqual(rail.rollup(.progress), L10n.format("%lld of %lld", 1, 3))
        XCTAssertEqual(rail.progress?.plan.steps.map(\.text), ["Read the parser", "Fix the bug", "Run the tests"])
        XCTAssertEqual(rail.progress?.plan.steps.first { $0.id == rail.progress?.currentStepID }?.text, "Fix the bug")
        XCTAssertEqual(rail.rollup(.changes), L10n.format("%lld files", 3))
        XCTAssertEqual(rail.rollup(.backgroundTasks), L10n.format("%lld running", 1))
        XCTAssertEqual(rail.settings?.model?.menu.title, "Opus · High")
        XCTAssertNotNil(rail.settings?.permission)

        var preferences = SessionRailPreferences()
        for kind in SessionRailCardKind.allCases { preferences.setHidden(kind, true) }
        XCTAssertEqual(rail.cards(preferences), [.environment])
        XCTAssertEqual(String(format: L10n.string("%lld of %lld", languageCode: "ko"), 1, 3), "3개 중 1개")
    }

    func testACodexTaskShowsItsPlanAndItsContextButNoBackgroundTasksCard() {
        let options = ComposerSessionOptionsProjection.make(
            harness: .codex, session: Fixtures.session(.codex),
            codexCapabilities: { var state = CodexCapabilityState(); state.modelCatalog = Fixtures.codexCatalog; return state }(),
            providerCapabilities: nil, providerUsage: nil, codexTokenUsage: Fixtures.codexTokenUsage, isAttached: true)
        let plan = CodexPlanState(explanation: "Two steps", steps: [
            CodexPlanStep(id: "1", text: "Write the test", status: .completed),
            CodexPlanStep(id: "2", text: "Make it pass", status: .pending)
        ])
        let rail = content(.codex, options: options, codexPlan: plan)
        XCTAssertEqual(rail.cards(SessionRailPreferences()), [.environment, .settings, .context, .progress])
        XCTAssertEqual(rail.rollup(.progress), L10n.format("%lld of %lld", 1, 2))
        XCTAssertEqual(rail.progress?.currentStepID, "2")
        XCTAssertNotNil(rail.context?.fraction)
        XCTAssertNil(rail.backgroundTasks)
    }

    func testAHarnessThatReportsLessGetsFewerCardsNotEmptyOnes() {
        let options = ComposerSessionOptionsProjection.make(
            harness: .openCode, session: Fixtures.session(.openCode), providerCapabilities: nil, providerUsage: nil,
            isAttached: false)
        let rail = content(.openCode, options: options)
        XCTAssertFalse(rail.has(.context))
        XCTAssertFalse(rail.has(.progress))
        XCTAssertFalse(rail.has(.usage))
        XCTAssertFalse(rail.has(.changes))
        XCTAssertFalse(rail.has(.backgroundTasks))
        XCTAssertTrue(rail.cards(SessionRailPreferences()).first == .environment)
        XCTAssertFalse(rail.cards(SessionRailPreferences()).contains(.goal))
    }

    func testAWorktreeTaskNamesItsWorktreeAndAPullRequestBringsTheChangesCard() {
        let worktree = SessionRecord(harness: .claudeCode,
                                     workspaceURL: URL(filePath: "/tmp/.yardlet/worktrees/yardlet/fix-parser"),
                                     runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Worktree task",
                                     originWorkspacePath: "/tmp/yardlet", worktreeName: "fix-parser",
                                     branch: "yardlet/fix-parser")
        let options = ComposerSessionOptions(harnessName: "Claude Code", input: HarnessComposerInputPolicy(harness: .claudeCode),
                                             submission: .providerInput)
        let pullRequest = TaskPullRequest(number: 42, url: URL(string: "https://github.com/o/r/pull/42")!, repository: nil,
                                          state: .open, checks: .failing)
        let rail = content(.claudeCode, options: options, pullRequest: pullRequest, session: worktree)
        XCTAssertEqual(rail.environment.locationTitle, L10n.string("Worktree"))
        XCTAssertEqual(rail.rollup(.environment), "fix-parser")
        XCTAssertEqual(rail.environment.branch, "yardlet/fix-parser")
        XCTAssertEqual(rail.rollup(.changes), "#42")
        XCTAssertTrue(rail.has(.changes))
    }

    func testAnAccountsFiveHourAndWeeklyWindowsComeFirst() {
        let snapshot = HarnessAccountSnapshot(
            id: "claude", harness: .claudeCode, providerID: nil, state: .signedIn, accountLabel: "me@example.com",
            accountOrganization: nil, accountPlan: nil, detail: "", credentialOwner: "", checkedAt: Date(timeIntervalSince1970: 10),
            usage: [
                AccountUsageMetric(id: "claude:opus", label: "Opus · 7 day limit", usedFraction: 0.5, detail: "", resetsAt: nil,
                                   evidence: .exactQuota),
                AccountUsageMetric(id: "claude:week", label: "7 day limit", usedFraction: 0.2, detail: "", resetsAt: nil,
                                   evidence: .exactQuota),
                AccountUsageMetric(id: "claude:session", label: "5 hour limit", usedFraction: 0.36, detail: "", resetsAt: nil,
                                   evidence: .exactQuota)
            ], canLogin: false, canLogout: false)
        let account = SessionRailAccount(choice: AccountChoice(harness: .claudeCode, connection: nil, snapshot: snapshot))
        XCTAssertEqual(account.name, "me@example.com")
        XCTAssertEqual(account.windows.map(\.id), ["claude:session", "claude:week"])
        XCTAssertEqual(account.windows.first?.remainingPercent ?? 0, 64, accuracy: 0.01)
    }

    func testOutputsAreTheDocumentsTheTaskWroteNewestFirst() throws {
        var projection = ClaudeSessionProjection()
        var builder = TranscriptBuilder()
        builder.appendUser("Write the report")
        func apply(_ json: String) throws {
            for payload in projection.payloads(from: try ClaudeWireCodec().decodeLine(Data(json.utf8))) {
                builder.apply(payload)
            }
        }
        func write(_ id: String, _ path: String) throws {
            try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"Write","input":{"file_path":"\#(path)","content":"x"}}]}}"#)
            try apply(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"File created successfully"}]}}"#)
        }
        let folder = Fixtures.workspace
        try write("w1", folder.appending(path: "docs/report.md").path(percentEncoded: false))
        try write("w2", folder.appending(path: "Sources/Parser.swift").path(percentEncoded: false))
        try write("w3", "/tmp/elsewhere/summary.txt")
        try write("w4", folder.appending(path: "docs/chart.png").path(percentEncoded: false))
        try write("w5", folder.appending(path: "docs/report.md").path(percentEncoded: false))
        try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"e1","name":"Edit","input":{"file_path":"\#(folder.appending(path: "docs/notes.md").path(percentEncoded: false))","old_string":"a","new_string":"b"}}]}}"#)
        try apply(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"e1","content":"ok"}]}}"#)
        try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"w6","name":"Write","input":{"file_path":"/tmp/elsewhere/draft.md","content":"x"}}]}}"#)

        let outputs = SessionRailContent.outputs(entries: builder.entries, codexChanges: [], workspaceURL: folder)
        XCTAssertEqual(outputs.map(\.name), ["report.md", "chart.png", "summary.txt"])
        let replayed = builder.entries.map { $0.made(at: TranscriptEntry.unrecordedTime) }
        XCTAssertEqual(SessionRailContent.outputs(entries: replayed, codexChanges: [], workspaceURL: folder).map(\.writtenAt),
                       [nil, nil, nil])
        let options = ComposerSessionOptions(harnessName: "Claude Code", input: HarnessComposerInputPolicy(harness: .claudeCode),
                                             submission: .providerInput)
        let rail = content(.claudeCode, options: options, entries: builder.entries)
        XCTAssertTrue(rail.cards(SessionRailPreferences()).contains(.outputs))
        XCTAssertEqual(rail.rollup(.outputs), "3")

        let added = CodexChangeHandoff(id: "t:i:0", turnID: "t", itemID: "i", relativePath: "notes/plan.md", status: "add",
                                       isApplied: true, verifiedURL: folder.appending(path: "notes/plan.md"), line: nil, column: nil)
        let updated = CodexChangeHandoff(id: "t:i:1", turnID: "t", itemID: "i", relativePath: "README.md", status: "update",
                                         isApplied: true, verifiedURL: folder.appending(path: "README.md"), line: nil, column: nil)
        let declined = CodexChangeHandoff(id: "t:j:0", turnID: "t", itemID: "j", relativePath: "/Users/example/Documents/passport.pdf",
                                          status: "add", isApplied: false,
                                          verifiedURL: URL(filePath: "/Users/example/Documents/passport.pdf"), line: nil, column: nil)
        XCTAssertEqual(SessionRailContent.outputs(entries: [], codexChanges: [added, updated, declined], workspaceURL: folder)
            .map(\.name), ["plan.md"])

        func picture(_ id: String, status: String, saved: String?, failure: JSONValue? = nil, at seconds: TimeInterval) -> CodexItemState {
            CodexItemState(id: id, lifecycle: .completed, completedAt: Date(timeIntervalSince1970: seconds),
                           content: .imageGeneration(CodexImageGenerationItem(status: status, result: "", revisedPrompt: nil,
                                                                              savedPath: saved, failure: failure)), raw: .null)
        }
        let codex = CodexTaskState(thread: CodexThreadState(id: "thread", preview: "", status: .notLoaded, turns: [CodexTurnState(
            id: "turn", status: .completed, startedAt: nil, itemsView: .full, items: [
                picture("p1", status: "completed", saved: "/tmp/generated/old.png", at: 100),
                picture("p2", status: "generating", saved: "/tmp/generated/running.png", at: 200),
                picture("p3", status: "failed", saved: "/tmp/generated/failed.png", failure: .string("no"), at: 300),
                picture("p4", status: "completed", saved: nil, at: 400),
                picture("p5", status: "completed", saved: "/tmp/generated/new.png", at: 500)
            ], plan: nil, tokenUsage: nil, raw: .null)], raw: .null))
        let railState = try XCTUnwrap(CodexRailStates().state(of: codex, for: UUID()))
        let pictures = SessionRailContent.generatedImages(in: railState)
        XCTAssertEqual(pictures.map(\.name), ["new.png", "old.png"])
        let written = TranscriptEntry(createdAt: Date(timeIntervalSince1970: 300), content: .activity(HarnessActivity(
            id: "w", kind: "Write", title: "Write", diff: HarnessActivityDiff(path: "/tmp/elsewhere/between.pdf", newText: "x")),
            state: .completed))
        XCTAssertEqual(SessionRailContent.outputs(entries: [written], codexChanges: [added], generatedFiles: pictures,
                                                  workspaceURL: folder).map(\.name),
                       ["new.png", "between.pdf", "old.png", "plan.md"])
    }

    func testTheRailMakesTheSameOfTheEntriesItReadsAsOfTheWholeTranscript() throws {
        var projection = ClaudeSessionProjection()
        var builder = TranscriptBuilder()
        func apply(_ line: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: line)
            for payload in projection.payloads(from: try ClaudeWireCodec().decodeLine(data)) { builder.apply(payload) }
        }
        func call(_ id: String, _ name: String, _ input: [String: Any], result: String?) throws {
            try apply(["type": "assistant", "message": ["content": [["type": "tool_use", "id": id, "name": name,
                                                                      "input": input]]]])
            guard let result else { return }
            try apply(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id,
                                                                 "content": result]]]])
        }
        for index in 0..<4 {
            builder.appendUser("Request \(index)")
            builder.apply(.assistantMessageCompleted("Looking at \(index)."))
            try call("bash-\(index)", "Bash", ["command": "swift build"], result: "ok")
        }
        builder.appendUser("Plan, delegate and suggest")
        try call("todo", "TodoWrite", ["todos": [["content": "Read", "status": "completed", "activeForm": "Reading"],
                                                 ["content": "Fix", "status": "in_progress", "activeForm": "Fixing"]]],
                 result: "Todos have been modified successfully")
        try call("doc", "Write", ["file_path": "/tmp/session-rail-notes/report.md", "content": "x"],
                 result: "File created successfully")
        try call("docs", "Agent", ["description": "Read the docs", "prompt": "Read docs/"], result: "The docs say so.")
        try call("survey", "Agent", ["description": "Survey", "prompt": "Survey", "run_in_background": true], result: nil)
        try apply(["type": "system", "subtype": "task_started", "task_id": "a-survey", "tool_use_id": "survey",
                   "description": "Survey", "task_type": "local_agent", "is_backgrounded": true])
        try call("shell", "Bash", ["command": "swift test", "run_in_background": true], result: nil)
        try apply(["type": "system", "subtype": "task_started", "task_id": "t-shell", "tool_use_id": "shell",
                   "description": "swift test", "task_type": "local_bash", "is_backgrounded": true])
        try call("run", "mcp__yardlet__run_agent", ["harness": "codex", "prompt": "Check the migration"],
                 result: "agent_id: \(UUID().uuidString)\nharness: codex · state: completed\n\nDone.")
        try call("spawn", "mcp__yardlet__spawn_task", ["title": "Remove the dead flag", "tldr": "It is never read.",
                                                       "prompt": "Delete the flag."],
                 result: TaskSuggestionToolCatalog.notedResult(taskID: "task_1a2b3c4d"))
        try call("edit", "Bash", ["command": "rm -rf build"], result: nil)
        builder.apply(.permissionRequested(PermissionRequest(id: "ask", title: "Run", detail: nil, command: "rm -rf build",
                                                             toolCallID: "edit")))
        builder.apply(.assistantDelta("Waiting on you."))

        let all = builder.entries
        let read = TranscriptTurns(all).railEntries
        XCTAssertFalse(read.contains { entry in
            switch entry.content {
            case .user, .assistant: true
            case let .activity(activity, _): activity.id.hasPrefix("bash-")
            default: false
            }
        }, "The requests, answers and plain calls are not read")
        let session = Fixtures.session(.claudeCode)
        func rail(_ entries: [TranscriptEntry]) -> SessionRailContent {
            SessionRailContent.make(
                session: session, projectName: "p", instructionSources: TaskInstructionSources(origin: .detected, paths: []),
                git: nil, options: SessionRailAgentsTests.options(.claudeCode), connectors: nil, account: nil,
                entries: entries, codexPlan: nil, pullRequest: nil, pullRequestState: nil,
                suggestionResolution: { _ in nil })
        }
        let whole = rail(all)
        XCTAssertEqual(rail(read), whole)
        XCTAssertNotNil(whole.progress)
        XCTAssertEqual(whole.agents?.agents.count, 3)
        XCTAssertEqual(whole.suggestions.map(\.id), ["task_1a2b3c4d"])
        XCTAssertEqual(whole.outputs.map(\.name), ["report.md"])
        XCTAssertEqual(whole.backgroundTasks?.rows.map(\.id), ["shell"])
        for (agents, tasks) in [(true, true), (true, false), (false, true)] {
            XCTAssertEqual(BackgroundTasksProjection(entries: read, includesAgents: agents, includesTasks: tasks),
                           BackgroundTasksProjection(entries: all, includesAgents: agents, includesTasks: tasks))
        }
        XCTAssertEqual(ConversationSessionStatusProjection.pendingPermissionCount(in: read), 1)
        XCTAssertEqual(ComposerSessionOptionsProjection.make(harness: .claudeCode, session: session, providerCapabilities: nil,
                                                             providerUsage: nil, entries: read, isAttached: true),
                       ComposerSessionOptionsProjection.make(harness: .claudeCode, session: session, providerCapabilities: nil,
                                                             providerUsage: nil, entries: all, isAttached: true))
    }

    func testTheRailMakesTheSameOfACodexThreadsRailStateAsOfTheWholeThread() throws {
        let noted = TaskSuggestionToolCatalog.notedResult(taskID: "task_1a2b3c4d")
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let json = #"""
        {"id":"codex-rail","turns":[
         {"id":"turn-0","status":"completed","items":[
          {"id":"u0","type":"userMessage","content":[{"type":"text","text":"Fix the parser"}]},
          {"id":"r0","type":"reasoning","summary":["Reading the parser"],"content":[]},
          {"id":"cmd0","type":"commandExecution","command":"swift build","cwd":"/tmp/codex-rail","status":"completed",
           "aggregatedOutput":"Build complete","exitCode":0},
          {"id":"fc0","type":"fileChange","status":"completed",
           "changes":[{"path":"/tmp/codex-rail/notes.md","kind":{"type":"add"},"diff":"+notes"}]},
          {"id":"ra0","type":"mcpToolCall","server":"yardlet","tool":"run_agent","status":"completed",
           "arguments":{"harness":"codex","prompt":"Check the migration"},
           "result":{"content":[{"type":"text","text":"agent_id: \#(UUID().uuidString)\nharness: codex · state: completed\n\nDone."}]}},
          {"id":"st0","type":"mcpToolCall","server":"yardlet","tool":"spawn_task","status":"completed",
           "arguments":{"title":"Remove the dead flag","tldr":"It is never read.","prompt":"Delete the flag."},
           "result":{"content":[{"type":"text","text":"\#(noted)"}]}},
          {"id":"a0","type":"agentMessage","text":"Fixed."}
         ]},
         {"id":"turn-1","status":"inProgress","items":[
          {"id":"u1","type":"userMessage","content":[{"type":"text","text":"Split the audit"}]},
          {"id":"c1","type":"collabAgentToolCall","tool":"spawnAgent","status":"completed","senderThreadId":"codex-rail",
           "receiverThreadIds":["child-a"],"prompt":"Audit the build scripts","model":"gpt-5.5",
           "agentsStates":{"child-a":{"status":"running"}}},
          {"id":"s1","type":"subAgentActivity","agentThreadId":"child-b","agentPath":"/root/explorer","kind":"started"},
          {"id":"m1","type":"mcpToolCall","server":"computer-use","tool":"screenshot","status":"completed","arguments":{},
           "result":{"content":[{"type":"image","data":"iVBORw0KGgo=","mimeType":"image/png"}]}},
          {"id":"a1","type":"agentMessage","text":"Working"}
         ]}
        ]}
        """#
        var whole = CodexTaskState(thread: try XCTUnwrap(CodexTaskDecoder().thread(
            from: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))))
        whole.thread?.turns[1].plan = CodexPlanState(explanation: nil, steps: [
            CodexPlanStep(id: "1", text: "Spawn the audit", status: .completed),
            CodexPlanStep(id: "2", text: "Read its report", status: .inProgress)
        ])
        whole.thread?.turns[1].tokenUsage = Fixtures.codexTokenUsage
        let reads = CodexRailStates(), task = UUID()
        let rail = try XCTUnwrap(reads.state(of: whole, for: task))
        XCTAssertEqual(rail.thread?.turns.flatMap(\.items).map(\.id), ["fc0", "ra0", "st0", "c1", "s1", "m1"],
                       "The requests, reasoning, commands and answers are not read")

        let session = Fixtures.session(.codex)
        let workspace = URL(filePath: "/tmp/codex-rail")
        func content(_ state: CodexTaskState) -> SessionRailContent {
            SessionRailContent.make(
                session: session, projectName: "p", instructionSources: TaskInstructionSources(origin: .detected, paths: []),
                git: nil, options: SessionRailAgentsTests.options(.codex), connectors: nil, account: nil, entries: [],
                codexPlan: state.thread?.turns.last(where: { $0.plan != nil })?.plan, pullRequest: nil,
                pullRequestState: nil, codexChanges: CodexWorkSurfaceProjection.changes(from: state, workspaceURL: workspace),
                codexState: state, suggestionResolution: { _ in nil })
        }
        let made = content(whole)
        XCTAssertEqual(content(rail), made)
        XCTAssertNotNil(made.progress)
        XCTAssertEqual(made.agents?.agents.count, 3)
        XCTAssertEqual(made.suggestions.map(\.id), ["task_1a2b3c4d"])
        XCTAssertEqual(made.outputs.map(\.name), ["notes.md"])
        XCTAssertNotNil(SessionRailComputerFrame.latest(in: whole))
        XCTAssertEqual(SessionRailComputerFrame.latest(in: rail), SessionRailComputerFrame.latest(in: whole))
        XCTAssertEqual(rail.thread?.turns.last?.tokenUsage, Fixtures.codexTokenUsage)

        guard case var .agentMessage(answer) = whole.thread?.turns[1].items[4].content else { return XCTFail() }
        answer.text += " on the audit"
        whole.thread?.turns[1].items[4].content = .agentMessage(answer)
        XCTAssertEqual(reads.state(of: whole, for: task), rail)
        let change = try XCTUnwrap(whole.thread?.turns[0].items[3])
        whole.thread?.turns[1].items.append(change)
        XCTAssertNotEqual(reads.state(of: whole, for: task), rail)
        XCTAssertNil(reads.state(of: nil, for: task))
    }

    func testChangeSummaryCountsNumstatLinesOnceAndBinaryFilesWithoutLines() {
        let summary = GitChangeSummary(numstat: "3\t1\tSources/A.swift\n-\t-\tAssets/logo.png\n10\t0\tSources/A.swift\n")
        XCTAssertEqual(summary.changedFiles, 2)
        XCTAssertEqual(summary.additions, 13)
        XCTAssertEqual(summary.deletions, 1)
        XCTAssertFalse(summary.isEmpty)
        XCTAssertTrue(GitChangeSummary(numstat: "").isEmpty)
    }

    func testGitHubRemotesGiveTheBranchPage() {
        XCTAssertEqual(GitHubRemote.webURL(fromRemote: "https://github.com/example/yardlet-macos.git")?.absoluteString,
                       "https://github.com/example/yardlet-macos")
        XCTAssertEqual(GitHubRemote.webURL(fromRemote: "git@github.com:example-org/web.git")?.absoluteString,
                       "https://github.com/example-org/web")
        XCTAssertEqual(GitHubRemote.webURL(fromRemote: "ssh://git@github.com/o/r")?.absoluteString, "https://github.com/o/r")
        XCTAssertNil(GitHubRemote.webURL(fromRemote: "https://gitlab.com/o/r.git"))
        let repository = URL(string: "https://github.com/o/r")!
        XCTAssertEqual(GitHubRemote.branchURL(repository: repository, branch: "feat/rail")?.absoluteString,
                       "https://github.com/o/r/tree/feat/rail")
    }

    static func claudeEntries() throws -> [TranscriptEntry] {
        var projection = ClaudeSessionProjection()
        var builder = TranscriptBuilder()
        builder.appendUser("Fix the parser bug")
        func apply(_ json: String) throws {
            for payload in projection.payloads(from: try ClaudeWireCodec().decodeLine(Data(json.utf8))) {
                builder.apply(payload)
            }
        }
        try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"todo","name":"TodoWrite","input":{"todos":[{"content":"Read the parser","status":"completed","activeForm":"Reading"},{"content":"Fix the bug","status":"in_progress","activeForm":"Fixing"},{"content":"Run the tests","status":"pending","activeForm":"Running"}]}}]}}"#)
        try apply(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"todo","content":"Todos have been modified successfully"}]}}"#)
        try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"doc","name":"Write","input":{"file_path":"/tmp/session-rail-notes/rail-design.md","content":"Rail notes"}}]}}"#)
        try apply(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"doc","content":"File created successfully"}]}}"#)
        try apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"shell","name":"Bash","input":{"command":"swift test","run_in_background":true}}]}}"#)
        try apply(#"{"type":"system","subtype":"task_started","task_id":"t-shell","tool_use_id":"shell","description":"swift test","task_type":"local_bash","is_backgrounded":true}"#)
        return builder.entries
    }
}
