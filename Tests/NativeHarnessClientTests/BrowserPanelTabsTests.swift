import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class BrowserPanelTabsTests: XCTestCase {
    private typealias Navigation = TaskSurfaceNavigationProjection

    private final class FakeConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        private var open: [BrowserTabID] = []
        var asksBeforeLeaving: Set<BrowserTabID> = []
        private(set) var closedTabs: [BrowserTabID] = []
        func send(_ command: BrowserHostCommand) {
            sent.append(command)
            switch command {
            case .open(let tab, _, _, _): open.append(tab)
            case .close(let tab): close(tab, reporting: false)
            case .requestClose(let tab) where asksBeforeLeaving.contains(tab):
                eventHandler?(.javaScriptDialog(tab: tab, dialog: BrowserJavaScriptDialog(
                    id: tab * 10, kind: .beforeUnload, message: "", defaultPrompt: "", origin: "", isReload: false)))
            case .requestClose(let tab): close(tab, reporting: true)
            case .javaScriptDialogResult(let tab, _, true, _) where asksBeforeLeaving.contains(tab): close(tab, reporting: true)
            case .shutdown: open.forEach { eventHandler?(.closed(tab: $0)) }
            default: break
            }
        }
        private func close(_ tab: BrowserTabID, reporting: Bool) {
            guard open.contains(tab) else { return }
            open.removeAll { $0 == tab }
            closedTabs.append(tab)
            if reporting { eventHandler?(.closed(tab: tab)) }
        }
        func terminate() { eventHandler?(.terminated(reason: "signal 15")) }
    }

    private var connection = FakeConnection()

    private func makeClient() -> BrowserHostClient {
        BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(80)) { [unowned self] in
            self.connection = FakeConnection()
            return self.connection
        }
    }

    private func id(_ key: UUID) -> String { Navigation.browserTabID(key) }

    private func closed() -> [BrowserTabID] {
        connection.closedTabs
    }

    func testABrowserTabIsASidePanelTabOfItsOwn() throws {
        let key = UUID()
        XCTAssertEqual(Navigation.browserKey(inTab: id(key)), key)
        XCTAssertNil(Navigation.browserKey(inTab: "browser"), "the + menu's Browser is no tab")
        XCTAssertNil(Navigation.browserKey(inTab: "browser:not-a-key"))
        XCTAssertTrue(Navigation.isTab(id(key)))
        XCTAssertFalse(Navigation.isTab("browser"))
        XCTAssertEqual(Navigation.placement(for: id(key)), .trailing)

        let first = UUID(), second = UUID()
        var state = Navigation.toggledPanelState(current: .init(), targetID: "browser", newBrowserKey: first)
        XCTAssertEqual(state.trailingSurfaceID, id(first))
        state = Navigation.showingNewBrowserTab(second, after: nil, in: state)
        state = Navigation.showing("diff", in: state)
        XCTAssertEqual(state.trailingTabs, [id(first), id(second), "diff"])
        XCTAssertEqual(Navigation.toggledPanelState(current: state, targetID: "browser").trailingSurfaceID, id(second))
        let onBrowser = Navigation.showing(id(first), in: state)
        XCTAssertNil(Navigation.toggledPanelState(current: onBrowser, targetID: "browser").trailingSurfaceID)

        let right = UUID()
        state = Navigation.showingNewBrowserTab(right, after: id(first), in: state)
        XCTAssertEqual(state.trailingTabs, [id(first), id(right), id(second), "diff"])
        XCTAssertEqual(state.trailingSurfaceID, id(right))

        let agent = UUID()
        state = Navigation.addingBrowserTab(agent, after: second, in: state)
        XCTAssertEqual(state.trailingTabs, [id(first), id(right), id(second), id(agent), "diff"])
        XCTAssertEqual(state.trailingSurfaceID, id(right))
        let unanchored = Navigation.addingBrowserTab(UUID(), after: nil, in: Navigation.showing("files", in: .init()))
        XCTAssertEqual(unanchored.trailingTabs.first, "files", "with no browser tab yet, at the end")
        XCTAssertEqual(unanchored.trailingSurfaceID, "files")

        XCTAssertEqual(Navigation.frontingBrowserTab(agent, in: state).trailingSurfaceID, id(agent))
        let review = Navigation.frontingBrowserTab(agent, in: Navigation.showing("diff", in: state))
        XCTAssertEqual(review.trailingSurfaceID, "diff")
        XCTAssertEqual(Navigation.latestBrowserTab(in: review), id(agent))
        let hidden = Navigation.frontingBrowserTab(agent, in: Navigation.hidingTrailing(state))
        XCTAssertNil(hidden.trailingSurfaceID)
        XCTAssertEqual(Navigation.reopenedTrailingTab(in: hidden), id(agent))

        XCTAssertEqual(Navigation.otherTabs(than: id(second), in: state), [id(first), id(right), id(agent), "diff"])
        XCTAssertEqual(Navigation.tabs(rightOf: id(second), in: state), [id(agent), "diff"])
        let closedRight = Navigation.closingTrailingTabs(Navigation.tabs(rightOf: id(first), in: state), in: state)
        XCTAssertEqual(closedRight.trailingTabs, [id(first)])
        XCTAssertEqual(closedRight.trailingSurfaceID, id(first))
        XCTAssertNil(Navigation.closingTrailingTabs(state.trailingTabs, in: state).trailingSurfaceID,
                     "the last tab closing hides the panel, a browser tab as any other")
    }

    func testAnOldBrowserTabBecomesOneSidePanelTabPerBrowserTabOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("BrowserPanelTabsTests")))
        let repository = UserDefaultsTaskWorkspaceRepository(defaults: defaults)
        let several = UUID(), one = UUID(), closedBrowser = UUID()
        func save(_ json: String, for id: UUID) {
            defaults.set(Data(json.utf8), forKey: "Yardlet.taskWorkspace.\(id.uuidString)")
        }
        save(#"""
        {"version":1,"panelsRevision":2,
         "panels":{"trailingSurfaceID":"browser","isTerminalPresented":false,
                   "trailingTabs":["diff","browser","files"],"recentTrailingTabs":["browser","files","diff"]},
         "layout":{"panelWidth":420,"terminalHeight":280,"isExpanded":false},
         "transcript":{"fraction":0,"followsLatest":true},"codex":{"fraction":0,"followsLatest":true},
         "browser":{"address":"https://b.test/","tabs":["https://a.test/","https://b.test/","https://c.test/"],"selectedTab":1}}
        """#, for: several)
        save(#"""
        {"version":1,"panelsRevision":2,
         "panels":{"isTerminalPresented":false,"trailingTabs":["browser"],"recentTrailingTabs":["browser"]},
         "layout":{"panelWidth":420,"terminalHeight":280,"isExpanded":false},
         "transcript":{"fraction":0,"followsLatest":true},"codex":{"fraction":0,"followsLatest":true},
         "browser":{"address":"https://one.test/"}}
        """#, for: one)
        save(#"""
        {"version":1,"panelsRevision":2,
         "panels":{"isTerminalPresented":false,"trailingTabs":["diff"],"recentTrailingTabs":["diff"]},
         "layout":{"panelWidth":420,"terminalHeight":280,"isExpanded":false},
         "transcript":{"fraction":0,"followsLatest":true},"codex":{"fraction":0,"followsLatest":true},
         "browser":{"address":"https://gone.test/"}}
        """#, for: closedBrowser)

        let store = TaskWorkspaceStore(repository: repository)
        let state = store.state(for: several)
        let keys = Navigation.browserKeys(in: state.panels)
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(state.panels.trailingTabs, ["diff"] + keys.map(id) + ["files"], "where Browser was, in order")
        XCTAssertEqual(state.panels.trailingSurfaceID, id(keys[1]), "the tab in front shows where Browser showed")
        XCTAssertEqual(state.panels.recentTrailingTabs, [id(keys[1]), "files", "diff", id(keys[0]), id(keys[2])])
        XCTAssertEqual(keys.map { state.browserTabs.tab($0)?.address }, ["https://a.test/", "https://b.test/", "https://c.test/"])
        XCTAssertEqual(TaskSidePanelTabs.browserTab(keys[0], in: state.browserTabs).title, "a.test",
                       "a page not loaded yet is named by its host")

        let lone = store.state(for: one)
        let loneKeys = Navigation.browserKeys(in: lone.panels)
        XCTAssertEqual(loneKeys.count, 1)
        XCTAssertEqual(lone.browserTabs.tab(loneKeys[0])?.address, "https://one.test/")
        XCTAssertEqual(store.state(for: closedBrowser).panels.trailingTabs, ["diff"],
                       "a Browser tab closed before stays closed")

        store.persistNow()
        let saved = try XCTUnwrap(repository.load(for: several))
        XCTAssertEqual(saved.panelsRevision, TaskWorkspaceSnapshot.fileTabsPanelsRevision)
        XCTAssertEqual(saved.browser?.pages?.map(\.key), keys)
        XCTAssertEqual(saved.browser?.tabs, ["https://a.test/", "https://b.test/", "https://c.test/"],
                       "a build before side-panel browser tabs still finds the pages")
        XCTAssertEqual(saved.browser?.selectedTab, 1)
        let restarted = TaskWorkspaceStore(repository: repository).state(for: several)
        XCTAssertEqual(restarted.panels, state.panels)
    }

    func testThePanelAndTheEngineKeepTheSameTabs() throws {
        let client = makeClient()
        let task = UUID()
        let store = TaskWorkspaceStore(browserClient: { client })
        let state = store.state(for: task)

        let first = try XCTUnwrap(state.openBrowserTab())
        XCTAssertEqual(state.panels.trailingSurfaceID, id(first))
        XCTAssertTrue(client.tabs(forSession: task).isEmpty, "nothing opens until the pane shows it")
        let firstTab = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        XCTAssertEqual(firstTab.key, first)
        XCTAssertTrue(client.tab(forSession: task) === firstTab)
        connection.eventHandler?(.address(tab: firstTab.id, url: "https://first.test/"))
        connection.eventHandler?(.title(tab: firstTab.id, title: "First"))
        XCTAssertEqual(TaskSidePanelTabs.browserTab(first, in: state.browserTabs).title, "First")

        let agentTab = try client.newTab(forSession: task, url: "https://agent.test/", viewport: .offscreenDefault,
                                         select: false)
        XCTAssertEqual(state.panels.trailingTabs, [id(first), id(agentTab.key)])
        XCTAssertEqual(state.panels.trailingSurfaceID, id(first))
        connection.eventHandler?(.loading(tab: agentTab.id, isLoading: true, canGoBack: false, canGoForward: false))
        connection.eventHandler?(.favicon(tab: agentTab.id, url: "https://agent.test/icon.png", png: Data([9])))
        XCTAssertEqual(state.browserTabs.tab(agentTab.key)?.isLoading, true)
        XCTAssertEqual(state.browserTabs.tab(agentTab.key)?.favicon, Data([9]))

        state.setPanels(Navigation.showing("diff", in: state.panels))
        agentTab.select()
        XCTAssertEqual(state.panels.trailingSurfaceID, "diff")
        state.setPanels(Navigation.toggledPanelState(current: state.panels, targetID: "browser"))
        XCTAssertEqual(state.panels.trailingSurfaceID, id(agentTab.key))

        state.setPanels(Navigation.showing(id(first), in: state.panels))
        XCTAssertTrue(client.tab(forSession: task) === firstTab, "the tab the panel shows is the agent's default")
        agentTab.select()
        XCTAssertEqual(state.panels.trailingSurfaceID, id(agentTab.key))

        agentTab.close()
        XCTAssertEqual(state.panels.trailingTabs, [id(first), "diff"])
        XCTAssertEqual(state.panels.trailingSurfaceID, id(first))
        XCTAssertNil(state.browserTabs.tab(agentTab.key))

        let third = try XCTUnwrap(state.openBrowserTab())
        let thirdTab = try XCTUnwrap(try state.openBrowserEngineTab(third, viewport: .offscreenDefault))
        state.setPanels(Navigation.showing("diff", in: state.panels))
        state.setPanels(Navigation.showing(id(third), in: state.panels))
        XCTAssertEqual(closed(), [agentTab.id])
        state.closeSidePanelTabs([id(third)])
        XCTAssertEqual(closed(), [agentTab.id, thirdTab.id])
        XCTAssertEqual(state.panels.trailingSurfaceID, "diff")
        XCTAssertEqual(state.panels.trailingTabs, [id(first), "diff"], "the closed tab does not come back")
        XCTAssertNil(client.tab(key: third, forSession: task))

        let asking = try XCTUnwrap(state.openBrowserTab())
        let askingTab = try XCTUnwrap(try state.openBrowserEngineTab(asking, viewport: .offscreenDefault))
        connection.asksBeforeLeaving.insert(askingTab.id)
        state.closeSidePanelTabs([id(asking)])
        XCTAssertEqual(state.panels.trailingSurfaceID, id(asking), "the tab stays while its page asks")
        let question = try XCTUnwrap(askingTab.closeQuestion)
        askingTab.send(.javaScriptDialogResult(tab: askingTab.id, dialog: question.id, accepted: false, text: nil))
        XCTAssertEqual(state.panels.trailingSurfaceID, id(asking), "Cancel keeps the tab")
        XCTAssertTrue(client.tab(key: asking, forSession: task) === askingTab)
        state.closeSidePanelTabs([id(asking)])
        let again = try XCTUnwrap(askingTab.closeQuestion, "the page asks again at the next close")
        askingTab.send(.javaScriptDialogResult(tab: askingTab.id, dialog: again.id, accepted: true, text: nil))
        XCTAssertEqual(state.panels.trailingTabs, [id(first), "diff"])
        XCTAssertEqual(state.panels.trailingSurfaceID, "diff")
        XCTAssertNil(client.tab(key: asking, forSession: task))
        XCTAssertEqual(closed(), [agentTab.id, thirdTab.id, askingTab.id])

        state.closeSidePanelTabs(Navigation.otherTabs(than: "diff", in: state.panels))
        XCTAssertEqual(state.panels.trailingTabs, ["diff"])
        XCTAssertTrue(client.tabs(forSession: task).isEmpty)
        XCTAssertEqual(closed(), [agentTab.id, thirdTab.id, askingTab.id, firstTab.id])

        try state.reopenClosedBrowserTab(viewport: .offscreenDefault)
        let reopened = try XCTUnwrap(client.tab(forSession: task))
        XCTAssertEqual(state.panels.trailingTabs, ["diff", id(reopened.key)])
        XCTAssertNotEqual(reopened.key, first)

        while Navigation.browserKeys(in: state.panels).count < BrowserHostClient.maxTabsPerSession {
            XCTAssertNotNil(state.openBrowserTab())
        }
        XCTAssertNil(state.openBrowserTab(), "a tenth does not open")
    }

    func testATasksTabsOfferThePagesTheyShowedAgain() throws {
        let client = makeClient()
        client.carriesFilledValue = { $0.contains("hunter22") }
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        let store = TaskWorkspaceStore(repository: repository, browserClient: { client })
        let state = store.state(for: task)
        let first = try XCTUnwrap(state.openBrowserTab())
        let firstTab = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        for page in ["https://docs.test/start", "https://docs.test/guide", "https://bank.test/login?password=hunter22"] {
            connection.eventHandler?(.address(tab: firstTab.id, url: page))
        }
        connection.eventHandler?(.title(tab: firstTab.id, title: "Guide"))
        let second = try XCTUnwrap(state.openBrowserTab())
        let secondTab = try XCTUnwrap(try state.openBrowserEngineTab(second, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: secondTab.id, url: "https://me:pw@issues.test/42"))
        connection.eventHandler?(.title(tab: secondTab.id, title: "Issue 42"))
        state.closeSidePanelTabs([id(second)])
        let offered = state.browserTabs.suggestedPages(limit: 6)
        XCTAssertEqual(offered.map(\.address), ["https://issues.test/42", "https://docs.test/start"],
                       "the closed tab first, then the page the open tab moved on from; not the page it shows")
        XCTAssertEqual(offered.map(\.title), ["Issue 42", ""])
        XCTAssertNotNil(offered[0].closed)
        XCTAssertFalse(state.browserTabs.visited.contains { $0.address.contains("hunter22") || $0.address.contains("pw@") })

        let third = try XCTUnwrap(state.openBrowserTab(address: "https://issues.test/42"))
        let thirdTab = try XCTUnwrap(try state.openBrowserEngineTab(third, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: thirdTab.id, url: "https://issues.test/42"))
        XCTAssertEqual(state.browserTabs.suggestedPages(limit: 6).map(\.address), ["https://docs.test/start"])
        XCTAssertNil(state.browserTabs.visited.first { $0.address == "https://issues.test/42" }?.closed)
        XCTAssertTrue(store.state(for: UUID()).browserTabs.suggestedPages(limit: 6).isEmpty)

        store.persistNow()
        let saved = try XCTUnwrap(repository.snapshots[task]?.browser?.visited)
        XCTAssertEqual(saved.map(\.address), state.browserTabs.visited.map(\.address))
        XCTAssertEqual(TaskWorkspaceState(snapshot: try XCTUnwrap(repository.snapshots[task])).browserTabs.visited, saved)

        UserDefaults.yardlet.set(false, forKey: BrowserPageSuggestionPreference.key)
        defer { UserDefaults.yardlet.removeObject(forKey: BrowserPageSuggestionPreference.key) }
        connection.eventHandler?(.address(tab: firstTab.id, url: "https://docs.test/later"))
        XCTAssertFalse(state.browserTabs.visited.contains { $0.address == "https://docs.test/later" })
        XCTAssertTrue(state.browserTabs.suggestedPages(limit: 6).isEmpty)
        store.persistNow()
        XCTAssertNil(repository.snapshots[task]?.browser?.visited)
        XCTAssertNotNil(repository.snapshots[task]?.browser?.pages, "the tabs themselves stay")
    }

    func testDiscardingASessionRemovesItsSavedAndLiveBrowserTabs() async throws {
        let client = makeClient()
        let repository = InMemoryTaskWorkspaceRepository()
        let task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/browser"),
                                 runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Preview")
        let model = AppModel(store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])),
                             runtimeSelections: RuntimeSelectionStore(defaults: UserDefaults(suiteName: testDefaultsSuite("BrowserDiscard"))!,
                                                                      discoversRuntimes: false),
                             taskWorkspaceRepository: repository, restoresIndexOnLaunch: false, browserClient: { client })
        let state = model.taskWorkspaces.state(for: task.id)
        let key = try XCTUnwrap(state.openBrowserTab(address: "https://preview.test/"))
        let tab = try XCTUnwrap(try state.openBrowserEngineTab(key, viewport: .offscreenDefault))
        model.taskWorkspaces.persistNow()
        XCTAssertNotNil(repository.load(for: task.id))
        try await model.discardSession(id: task.id)
        model.taskWorkspaces.persistNow()
        XCTAssertTrue(tab.isClosed)
        XCTAssertNil(repository.load(for: task.id))
        XCTAssertTrue(client.tabs(forSession: task.id).isEmpty)
        XCTAssertNil(client.rememberedTabs(forSession: task.id))
        await model.shutdown()
    }

    func testALocalPageOpensInANewShownTab() throws {
        let client = makeClient()
        let state = TaskWorkspaceStore(browserClient: { client }).state(for: UUID())
        let page = URL(filePath: "/tmp/site/index.html")
        XCTAssertTrue(state.openBrowserPage(page))
        let key = try XCTUnwrap(Navigation.browserKeys(in: state.panels).last)
        XCTAssertEqual(state.panels.trailingSurfaceID, id(key))
        _ = try XCTUnwrap(try state.openBrowserEngineTab(key, viewport: .offscreenDefault))
        XCTAssertTrue(BrowserURLPolicy.isAllowed(page.absoluteString))
        XCTAssertTrue(connection.sent.contains { command in
            if case .open(_, "file:///tmp/site/index.html", _, _) = command { return true } else { return false }
        })
    }

    func testTabsLostWithTheHostStayAsTabsAndComeBackTogether() throws {
        let client = makeClient()
        let task = UUID()
        let state = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let first = try XCTUnwrap(state.openBrowserTab(address: "https://a.test/"))
        let firstTab = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        let second = try XCTUnwrap(state.openBrowserTab(address: "https://b.test/"))
        let secondTab = try XCTUnwrap(try state.openBrowserEngineTab(second, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: firstTab.id, url: "https://a.test/"))
        connection.eventHandler?(.address(tab: secondTab.id, url: "https://b.test/"))
        let panels = state.panels

        connection.eventHandler?(.terminated(reason: "crashed"))
        XCTAssertEqual(state.panels, panels, "the panel keeps the tabs the host lost")

        state.setPanels(Navigation.showing(id(first), in: state.panels))
        let shown = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        XCTAssertEqual(client.tabs(forSession: task).map(\.key), [first, second])
        XCTAssertTrue(client.tab(forSession: task) === shown)
        XCTAssertEqual(state.panels.trailingTabs, panels.trailingTabs)
    }

    func testTabsSavedBeforeARestartAreTheTabsTheAgentFinds() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("BrowserPanelTabsTests")))
        let repository = UserDefaultsTaskWorkspaceRepository(defaults: defaults)
        let task = UUID()
        let before = makeClient()
        let store = TaskWorkspaceStore(repository: repository, browserClient: { before })
        let state = store.state(for: task)
        let first = try XCTUnwrap(state.openBrowserTab(address: "https://a.test/"))
        let blank = try XCTUnwrap(state.openBrowserTab())
        let second = try XCTUnwrap(state.openBrowserTab(address: "https://b.test/"))
        let shown = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: shown.id, url: "https://a.test/next"))
        let agentTab = try before.newTab(forSession: task, url: "https://c.test/", viewport: .offscreenDefault,
                                         select: false)
        connection.eventHandler?(.address(tab: agentTab.id, url: "https://c.test/"))
        let panels = state.panels
        before.terminateHost()
        XCTAssertEqual(state.panels, panels, "quitting keeps the panel's tabs")
        store.persistNow()
        let c = agentTab.key

        let after = makeClient()
        let restarted = TaskWorkspaceStore(repository: repository, browserClient: { after })
        let tabs = BrowserAgentTabs { after }
        tabs.prepareSession = { _ = restarted.state(for: $0) }
        let restored = restarted.state(for: task)
        XCTAssertEqual(Navigation.browserKeys(in: restored.panels), [first, second, c],
                       "a blank tab is not saved and does not come back as a ghost")
        XCTAssertEqual(after.rememberedTabs(forSession: task)?.keys, [first, second, c],
                       "the pages the panel saved wait for the engine")
        XCTAssertEqual(after.rememberedTabs(forSession: task)?.addresses,
                       ["https://a.test/next", "https://b.test/", "https://c.test/"], "each at the page it showed")
        XCTAssertTrue(after.tabs(forSession: task).isEmpty)

        let loaded: () -> [String] = {
            self.connection.sent.compactMap { command -> String? in
                if case .open(_, let url, _, _) = command { url } else { nil }
            }
        }
        let list = try tabs.tabs(for: task)
        XCTAssertEqual(list.tabs.count, 3)
        XCTAssertEqual(after.tabs(forSession: task).map(\.key), [first, second, c])
        XCTAssertEqual(loaded(), ["https://b.test/"])
        _ = try tabs.page(for: task, tabID: list.tabs[0].id)
        XCTAssertEqual(loaded(), ["https://b.test/", "https://a.test/next"])
        XCTAssertEqual(after.tab(forSession: task)?.key, second)
        _ = try tabs.select(list.tabs[2].id, for: task)
        XCTAssertEqual(loaded(), ["https://b.test/", "https://a.test/next", "https://c.test/"])
        XCTAssertEqual(Navigation.browserKeys(in: restored.panels), [first, second, c])
    }

    func testTheNewTaskScreensTabsAreTheTasksSamePanelTabs() throws {
        let client = makeClient()
        let store = TaskWorkspaceStore(browserClient: { client })
        let draft = store.draft
        let first = try XCTUnwrap(draft.openBrowserTab(address: "https://a.test/"))
        let firstTab = try XCTUnwrap(try draft.openBrowserEngineTab(first, viewport: .offscreenDefault))
        let second = try XCTUnwrap(draft.openBrowserTab())
        _ = try draft.openBrowserEngineTab(second, viewport: .offscreenDefault)
        let panels = draft.panels
        let sent = connection.sent.count

        let task = UUID()
        store.handOffDraft(to: task)
        client.moveTabs(fromSession: TaskWorkspaceStore.draftID, toSession: task)
        let state = store.state(for: task)
        XCTAssertEqual(state.panels, panels)
        XCTAssertEqual(client.tabs(forSession: task).map(\.key), [first, second])
        XCTAssertTrue(client.tab(forSession: task)?.key == second)
        XCTAssertTrue(firstTab.session == task)
        XCTAssertEqual(state.browserTabs.tab(first)?.address, "https://a.test/")
        XCTAssertEqual(draft.panels, .init(), "the new-task screen starts over")
        XCTAssertEqual(connection.sent.count, sent, "nothing reaches the host; the pages go on")
    }

    func testANewTabsAddressFieldFollowsThePageUntilThePersonTypes() throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab())
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))
        XCTAssertTrue(controller.isEditingAddress)
        XCTAssertEqual(controller.addressInput, "")

        connection.eventHandler?(.address(tab: tab.id, url: "http://localhost:3100/erp/review"))
        XCTAssertEqual(controller.addressInput, "http://localhost:3100/erp/review", "before, it stayed empty")
        XCTAssertTrue(controller.isEditingAddress, "still focused")

        controller.addressInput = "github.com/y"
        connection.eventHandler?(.address(tab: tab.id, url: "http://localhost:3100/erp/list"))
        XCTAssertEqual(controller.addressInput, "github.com/y", "what the person typed stays")
        controller.isEditingAddress = false
        connection.eventHandler?(.address(tab: tab.id, url: "http://localhost:3100/erp/next"))
        XCTAssertEqual(controller.addressInput, "http://localhost:3100/erp/next")
    }

    func testThePagesStatusAndMenuKeepFilledValuesAndLocalFilesIn() throws {
        let client = makeClient()
        client.carriesFilledValue = { $0.contains("s3cret") }
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab())
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))
        connection.eventHandler?(.address(tab: tab.id, url: "https://a.test/"))

        connection.eventHandler?(.statusText(tab: tab.id, text: "https://a.test/next"))
        XCTAssertEqual(controller.statusText, "https://a.test/next")
        connection.eventHandler?(.statusText(tab: tab.id, text: "https://evil.test/?p=s3cret"))
        XCTAssertNil(controller.statusText, "a filled password showed at the lower left")
        connection.eventHandler?(.statusText(tab: tab.id, text: "https://a.test/" + String(repeating: "x", count: 5000)))
        XCTAssertEqual(controller.statusText?.count, BrowserHostPaneController.statusTextLength)
        connection.eventHandler?(.address(tab: tab.id, url: "https://a.test/other"))
        XCTAssertNil(controller.statusText, "the status outlived its page")

        func offered(_ menu: BrowserContextMenu) -> [String] {
            let items = controller.pageMenuItems(for: menu)
            return (items.leading + items.following).map(\.title)
        }
        for link in ["javascript:alert(1)", "chrome://settings", "mailto:a@a.test", "file:///etc/hosts", "data:text/html,x"] {
            XCTAssertEqual(offered(BrowserContextMenu(id: 1, x: 0, y: 0, items: [], linkURL: link)), [], link)
        }
        XCTAssertEqual(offered(BrowserContextMenu(id: 1, x: 0, y: 0, items: [], sourceURL: "file:///etc/x.png", isImage: true)), [])
        XCTAssertEqual(offered(BrowserContextMenu(id: 1, x: 0, y: 0, items: [], sourceURL: "data:image/png;base64,AA==",
                                                  isImage: true)).count, 3, "a data: image opens, saves and copies")

        let sent = connection.sent.count
        let secretLink = BrowserContextMenu(id: 1, x: 0, y: 0, items: [], linkURL: "https://evil.test/?p=s3cret")
        controller.pageMenuItems(for: secretLink).leading.first?.action?()
        XCTAssertFalse(connection.sent.dropFirst(sent).contains { if case .open = $0 { true } else { false } })
        XCTAssertEqual(controller.notice, L10n.string(
            "The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        let secretSearch = BrowserContextMenu(id: 1, x: 0, y: 0, items: [], selectionText: "s3cret")
        controller.pageMenuItems(for: secretSearch).following.first?.action?()
        XCTAssertFalse(connection.sent.dropFirst(sent).contains { if case .open = $0 { true } else { false } })

        connection.eventHandler?(.address(tab: tab.id, url: "file:///Users/a/page.html"))
        XCTAssertEqual(offered(BrowserContextMenu(id: 1, x: 0, y: 0, items: [], linkURL: "file:///Users/a/next.html")).count, 2)
    }

    func testThePaneFollowsThePanelWithoutTheWindowDrawing() async throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let first = try XCTUnwrap(workspace.openBrowserTab())
        let controller = BrowserHostPaneController(session: task, key: first, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)

        let agentTab = try client.newTab(forSession: task, url: "https://agent.test/", viewport: .offscreenDefault,
                                         select: true)
        agentTab.close()
        let second = try XCTUnwrap(workspace.openBrowserTab())
        for _ in 0..<1000 where controller.key != second { await Task.yield() }
        XCTAssertEqual(controller.key, second)
        XCTAssertTrue(controller.tab === client.tab(key: second, forSession: task))
        XCTAssertTrue(controller.isEditingAddress, "a new tab's address field is ready")
    }

    func testAPanelOutOfTheWindowLetsItsTabGoUntilItIsBack() throws {
        let client = makeClient()
        client.isMemorySaverOn = true
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let content = NSView(frame: view.frame)
        window.contentView = content
        content.addSubview(view)
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))
        XCTAssertTrue(tab.isPanelAttached)

        view.removeFromSuperview()
        XCTAssertFalse(tab.isPanelAttached, "the kept panel held the tab")
        connection.eventHandler?(.discarded(tab: tab.id))
        XCTAssertTrue(tab.isDiscarded, "the panel woke the tab at once")

        let sentBefore = connection.sent.count
        content.addSubview(view)
        XCTAssertTrue(tab.isPanelAttached)
        XCTAssertTrue(connection.sent[sentBefore...].contains(.navigation(tab: tab.id, action: .reload)), "its page loads again")
        XCTAssertFalse(tab.isDiscarded)
        controller.detach()
        XCTAssertFalse(tab.isPanelAttached)
    }

    func testAKeptPanelLeavesTheShownPanelItsTabs() async throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let first = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let kept = BrowserHostPaneController(session: task, key: first, workspace: workspace, client: client)
        let keptView = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        kept.attach(keptView)
        XCTAssertNil(client.tab(key: first, forSession: task), "the kept panel opens nothing")
        let shown = BrowserHostPaneController(session: task, key: first, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        shown.attach(view)
        let firstTab = try XCTUnwrap(client.tab(key: first, forSession: task))
        try await waitUntil { kept.tab === firstTab }
        XCTAssertTrue(firstTab.panel === shown)

        let second = try XCTUnwrap(workspace.openBrowserTab())
        try await waitUntil { shown.key == second && kept.key == second && shown.tab != nil }
        let secondTab = try XCTUnwrap(shown.tab)
        XCTAssertTrue(secondTab.panel === shown)
        XCTAssertTrue(shown.isEditingAddress, "the shown panel's address field is ready")
        XCTAssertFalse(kept.isEditingAddress)
        let opened = connection.sent.compactMap { command -> BrowserViewport? in
            if case .open(secondTab.id, _, let viewport, _) = command { return viewport }
            return nil
        }
        XCTAssertEqual(opened.map(\.width), [800], "opened at the shown panel's size")

        for (key, tab) in [(first, firstTab), (second, secondTab), (first, firstTab)] {
            workspace.setPanels(Navigation.showing(id(key), in: workspace.panels))
            try await waitUntil { shown.tab === tab && kept.tab === tab }
            XCTAssertTrue(tab.panel === shown)
            XCTAssertNotNil(tab.eventHandler)
            XCTAssertEqual(view.tabID, tab.id)
            XCTAssertNil(keptView.tabID)
        }

        workspace.setPanels(Navigation.showing(id(second), in: workspace.panels))
        try await waitUntil { shown.tab === secondTab }
        workspace.closeSidePanelTabs([id(second)])
        try await waitUntil { shown.tab === firstTab && kept.tab === firstTab }
        XCTAssertTrue(firstTab.panel === shown)
        XCTAssertNotNil(firstTab.eventHandler)
        XCTAssertEqual(view.tabID, firstTab.id)
    }

    func testAPanelThatDoesNotShowTheTabLeavesItsHandlers() async throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let shown = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        shown.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))
        client.setPanelKeyboard(true, on: tab)

        let other = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let otherView = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let otherWindow = NSWindow(contentRect: otherView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        otherWindow.contentView = otherView
        defer { withExtendedLifetime(otherWindow) {} }
        other.attach(otherView)
        XCTAssertTrue(tab.panel === other, "the panel shown last takes the tab")
        otherWindow.contentView = nil
        view.removeFromSuperview()
        window.contentView = view
        XCTAssertTrue(tab.panel === shown)
        client.setPanelKeyboard(true, on: tab)

        otherView.onKeyboardChange?(false)
        XCTAssertTrue(tab.hasPanelKeyboard, "the other panel's view does not speak for the tab")
        other.detach()
        XCTAssertTrue(tab.panel === shown)
        XCTAssertNotNil(tab.eventHandler)
        XCTAssertTrue(tab.hasPanelKeyboard)
        XCTAssertEqual(view.tabID, tab.id)
    }

    func testAPanelBackInTheWindowOpensATabTheHostLost() async throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let content = NSView(frame: view.frame)
        window.contentView = content
        content.addSubview(view)
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let lost = try XCTUnwrap(controller.tab)

        view.removeFromSuperview()
        connection.terminate()
        XCTAssertNil(controller.tab)

        content.addSubview(view)
        try await waitUntil { controller.tab != nil && controller.tab !== lost }
        let tab = try XCTUnwrap(controller.tab)
        XCTAssertTrue(tab.panel === controller)
        XCTAssertTrue(tab.isPanelAttached)
        XCTAssertTrue(connection.sent.contains { if case .open(tab.id, _, _, _) = $0 { true } else { false } })
    }

    func testAPanelBackInTheWindowKeepsAnEmulatedViewport() async throws {
        let answering = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60)) { answering }
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let content = NSView(frame: view.frame)
        window.contentView = content
        content.addSubview(view)
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))

        view.removeFromSuperview()
        tab.sizeForRemote(BrowserViewportEmulation(width: 390, height: 844, mobile: true, owner: .remote))
        await tab.waitForEmulation()
        XCTAssertEqual(tab.viewport?.width, 390)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let sentBefore = answering.sent.count
        content.addSubview(view)
        let resizes = answering.sent.dropFirst(sentBefore).compactMap { command -> BrowserViewport? in
            if case let .resize(id, viewport) = command, id == tab.id { return viewport }
            return nil
        }
        XCTAssertTrue(resizes.allSatisfy { $0.width == 390 }, "a resize to the view's size: \(resizes)")
        XCTAssertTrue(tab.panel === controller)
        XCTAssertEqual(tab.viewport?.width, 390)
    }

    func testReleasingAnEmulatedPanelDoesNotOverwriteRemoteViewport() async throws {
        let answering = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60)) { answering }
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        let key = try XCTUnwrap(workspace.openBrowserTab(address: "https://a.test/"))
        let controller = BrowserHostPaneController(session: task, key: key, workspace: workspace, client: client)
        let view = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        controller.attach(view)
        let tab = try XCTUnwrap(client.tab(key: key, forSession: task))

        tab.sizeForRemote(BrowserViewportEmulation(width: 390, height: 844, mobile: true, owner: .remote))
        await tab.waitForEmulation()
        XCTAssertEqual(tab.viewport?.width, 390)
        XCTAssertEqual(tab.viewport?.height, 844)
        XCTAssertEqual(tab.viewport?.scale, 2)

        let sentBefore = answering.sent.count
        controller.detach()
        let resizesAfterRelease = answering.sent.dropFirst(sentBefore).compactMap { command -> BrowserViewport? in
            if case let .resize(id, viewport) = command, id == tab.id { return viewport }
            return nil
        }
        XCTAssertTrue(resizesAfterRelease.isEmpty, "Releasing an emulated tab must not send host-bounds resize: \(resizesAfterRelease)")
        XCTAssertEqual(tab.viewport?.width, 390)
    }

    func testTheStripShowsEachBrowserTabWithItsTitleAndIcon() throws {
        let directory = try WindowlessRender.directory("browser-panel-tabs-render")
        let tabs = TaskBrowserTabs()
        let keys = (0..<4).map { _ in UUID() }
        tabs.update(keys[0], address: "https://github.com/example/yardlet", title: "example/yardlet",
                    favicon: Self.icon(.systemPurple), isLoading: false)
        tabs.update(keys[1], address: "http://localhost:3000/", title: "", favicon: nil, isLoading: false)
        tabs.update(keys[2], address: "https://example.com/", title: "Example Domain", favicon: nil, isLoading: true)
        tabs.update(keys[3], address: nil, title: "about:blank", favicon: nil, isLoading: false)
        tabs.mark(keys[0], wait: nil, site: nil, isAgentUsing: false, audio: .playing)
        tabs.mark(keys[1], wait: nil, site: nil, isAgentUsing: false, audio: .muted, isMuted: true)
        tabs.mark(keys[2], wait: nil, site: nil, isAgentUsing: false, isMuted: true)
        let muting = MuteRecorder()
        let ids = keys.map(id)
        let titles = keys.map { TaskSidePanelTabs.browserTab($0, in: tabs).title }
        XCTAssertEqual(titles, ["example/yardlet", "localhost", "Example Domain", L10n.string("New tab")])
        let review = try XCTUnwrap(TaskSidePanelTabs.tab("diff"))
        let navigation = WorkSurfaceNavigation(
            tabs: [review] + keys.map { TaskSidePanelTabs.browserTab($0, in: tabs) },
            activeID: ids[0],
            choices: TaskSidePanelTabs.choices(canOpenSideChat: true),
            select: { _ in }, open: { _ in }, closeTab: { _ in }, closeTabs: { _ in }, closePanel: {},
            browserMenu: BrowserTabMenuActions(address: { _ in nil }, isOpen: { _ in true }, newTabToTheRight: { _ in },
                                               reload: { _ in }, duplicate: { _ in },
                                               setMuted: { key, muted in muting.calls.append((key, muted)) },
                                               canMute: { _ in true }))
        for appearance in WindowlessRender.Appearance.allCases {
            let header = WorkSurfaceHeader(title: titles[0], systemName: "globe", favicon: Self.icon(.systemPurple),
                                           workspaceURL: URL(filePath: "/tmp/yardlet"), status: L10n.string("Ready"),
                                           onClose: {}) { EmptyView() }
                .environment(\.workSurfaceNavigation, navigation)
                .frame(width: 760)
                .environment(\.colorScheme, appearance.colorScheme)
            let host = WindowlessRender.Host(header, size: NSSize(width: 760, height: 42), appearance: appearance)
            host.settle(passes: 10, interval: 0.02)
            try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "strip-\(appearance.suffix).png"))
            let labels = host.accessibilityElements().map(\.label)
            for title in titles.dropFirst() { XCTAssertTrue(labels.contains(title), "tab \(title): \(labels)") }
            XCTAssertTrue(labels.contains(L10n.string("Review")))
            XCTAssertTrue(labels.contains(L10n.format("Mute tab %@", titles[0])), "\(labels)")
            XCTAssertTrue(labels.contains(L10n.format("Unmute tab %@", titles[1])), "\(labels)")
            XCTAssertFalse(labels.contains(L10n.format("Unmute tab %@", titles[2])), "a silent muted tab shows no speaker")
            XCTAssertFalse(labels.contains(L10n.format("Mute tab %@", titles[3])), "a silent tab shows no speaker")
            for (index, muted) in [(2, true), (3, false)] {
                let menu = try host.contextMenu(forAccessibilityLabel: titles[index])
                let item = try XCTUnwrap(menu.items.first { [L10n.string("Mute Tab"), L10n.string("Unmute Tab")].contains($0.title) },
                                         "\(menu.items.map(\.title))")
                XCTAssertEqual(item.title, L10n.string(muted ? "Unmute Tab" : "Mute Tab"), titles[index])
                muting.calls.removeAll()
                menu.performActionForItem(at: menu.index(of: item))
                XCTAssertEqual(muting.calls.map(\.0), [keys[index]])
                XCTAssertEqual(muting.calls.map(\.1), [!muted], titles[index])
            }
            host.close()
        }
    }

    @MainActor final class MuteRecorder {
        var calls: [(UUID, Bool)] = []
    }

    func testSavedGhostBlankTabsAreRemovedOnRestoreAndOnBrowserAttach() throws {
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        let realA = UUID(), realB = UUID(), blankOne = UUID(), blankTwo = UUID()

        let pages = [
            BrowserTabPage(key: realA, address: "https://a.test/", title: "A"),
            BrowserTabPage(key: blankOne, address: "", title: ""),
            BrowserTabPage(key: realB, address: "https://b.test/", title: "B"),
            BrowserTabPage(key: blankTwo, address: "", title: ""),
        ]
        let tabIDs = pages.map { Navigation.browserTabID($0.key) }
        repository.snapshots[task] = TaskWorkspaceSnapshot(
            panels: .init(trailingSurfaceID: tabIDs[0], trailingTabs: tabIDs),
            browser: BrowserPreviewPreferences(address: "https://a.test/", pages: pages),
            panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision)

        let store = TaskWorkspaceStore(repository: repository)
        let state = store.state(for: task)
        let keys = Navigation.browserKeys(in: state.panels)
        XCTAssertEqual(keys, [realA, realB],
                       "blank-address tabs from the saved snapshot are stripped on restore")
        XCTAssertNil(state.browserTabs.tab(blankOne))
        XCTAssertNil(state.browserTabs.tab(blankTwo))
        XCTAssertEqual(state.browserTabs.tab(realA)?.address, "https://a.test/")
        XCTAssertEqual(state.browserTabs.tab(realB)?.address, "https://b.test/")
        XCTAssertEqual(state.panels.trailingSurfaceID, id(realA))
    }

    func testHostTerminationCleansUpBlankBrowserTabs() throws {
        let client = makeClient()
        let task = UUID()
        let store = TaskWorkspaceStore(browserClient: { client })
        let state = store.state(for: task)
        let first = try XCTUnwrap(state.openBrowserTab(address: "https://a.test/"))
        let firstTab = try XCTUnwrap(try state.openBrowserEngineTab(first, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: firstTab.id, url: "https://a.test/"))
        let blank = try XCTUnwrap(state.openBrowserTab())
        _ = try state.openBrowserEngineTab(blank, viewport: .offscreenDefault)
        let second = try XCTUnwrap(state.openBrowserTab(address: "https://b.test/"))
        let secondTab = try XCTUnwrap(try state.openBrowserEngineTab(second, viewport: .offscreenDefault))
        connection.eventHandler?(.address(tab: secondTab.id, url: "https://b.test/"))
        XCTAssertEqual(Navigation.browserKeys(in: state.panels), [first, blank, second])

        client.terminateHost()
        XCTAssertEqual(Navigation.browserKeys(in: state.panels), [first, second],
                       "host termination removes blank tabs that the engine did not remember")
        XCTAssertNil(state.browserTabs.tab(blank))
        XCTAssertNotNil(state.browserTabs.tab(first))
        XCTAssertNotNil(state.browserTabs.tab(second))
    }

    func testNewBlankTabIsNotRemovedWhileBrowserIsActive() throws {
        let client = makeClient()
        let task = UUID()
        let store = TaskWorkspaceStore(browserClient: { client })
        let state = store.state(for: task)
        let first = try XCTUnwrap(state.openBrowserTab(address: "https://a.test/"))
        _ = try state.openBrowserEngineTab(first, viewport: .offscreenDefault)
        let blank = try XCTUnwrap(state.openBrowserTab())
        XCTAssertEqual(Navigation.browserKeys(in: state.panels), [first, blank],
                       "a fresh blank tab stays while the browser is active")
        let blankTab = try XCTUnwrap(try state.openBrowserEngineTab(blank, viewport: .offscreenDefault))
        XCTAssertEqual(client.tabs(forSession: task).map(\.key), [first, blank])
        XCTAssertNotNil(blankTab)
    }

    func testRestoreMovesAwayFromBlankSurfaceID() throws {
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        let real = UUID(), blank = UUID()
        let pages = [
            BrowserTabPage(key: blank, address: "", title: ""),
            BrowserTabPage(key: real, address: "https://a.test/", title: "A"),
        ]
        let tabIDs = pages.map { Navigation.browserTabID($0.key) }
        repository.snapshots[task] = TaskWorkspaceSnapshot(
            panels: .init(trailingSurfaceID: tabIDs[0], trailingTabs: tabIDs),
            browser: BrowserPreviewPreferences(address: "", pages: pages),
            panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision)
        let state = TaskWorkspaceStore(repository: repository).state(for: task)
        XCTAssertEqual(Navigation.browserKeys(in: state.panels), [real])
        XCTAssertEqual(state.panels.trailingSurfaceID, id(real),
                       "the shown tab moves to the remaining real tab")
    }

    func testRestoreWithOneBlankTabKeepsIt() throws {
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        let blank = UUID()
        let pages = [BrowserTabPage(key: blank, address: "", title: "")]
        let tabIDs = pages.map { Navigation.browserTabID($0.key) }
        repository.snapshots[task] = TaskWorkspaceSnapshot(
            panels: .init(trailingSurfaceID: tabIDs[0], trailingTabs: tabIDs),
            browser: BrowserPreviewPreferences(address: "", pages: pages),
            panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision)
        let state = TaskWorkspaceStore(repository: repository).state(for: task)
        XCTAssertEqual(Navigation.browserKeys(in: state.panels), [blank],
                       "a single blank tab (e.g. from ⌘4) survives restore")
        XCTAssertEqual(state.panels.trailingSurfaceID, id(blank))
    }

    func testRestoreWithMultipleBlankTabsKeepsOnlyOne() throws {
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        let blankA = UUID(), blankB = UUID(), blankC = UUID()
        let pages = [
            BrowserTabPage(key: blankA, address: "", title: ""),
            BrowserTabPage(key: blankB, address: "", title: ""),
            BrowserTabPage(key: blankC, address: "", title: ""),
        ]
        let tabIDs = pages.map { Navigation.browserTabID($0.key) }
        repository.snapshots[task] = TaskWorkspaceSnapshot(
            panels: .init(trailingSurfaceID: tabIDs[1], trailingTabs: tabIDs),
            browser: BrowserPreviewPreferences(address: "", pages: pages),
            panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision)
        let state = TaskWorkspaceStore(repository: repository).state(for: task)
        let keys = Navigation.browserKeys(in: state.panels)
        XCTAssertEqual(keys.count, 1, "duplicate blank tabs are trimmed to one")
        XCTAssertEqual(keys.first, blankB, "the shown blank tab is the one kept")
    }

    func testInitialBrowserSurfaceKeepsItsBlankTab() throws {
        let store = TaskWorkspaceStore()
        let state = store.state(for: UUID(), initialSurface: "browser")
        let keys = Navigation.browserKeys(in: state.panels)
        XCTAssertEqual(keys.count, 1, "the initial browser tab is kept")
        XCTAssertNotNil(state.panels.trailingSurfaceID)
    }

    func testExcessBrowserTabsAreTrimmedOnRestore() throws {
        let repository = InMemoryTaskWorkspaceRepository()
        let task = UUID()
        var pages: [BrowserTabPage] = []
        for i in 0..<12 {
            pages.append(BrowserTabPage(key: UUID(), address: "https://\(i).test/", title: "\(i)"))
        }
        let tabIDs = pages.map { Navigation.browserTabID($0.key) }
        repository.snapshots[task] = TaskWorkspaceSnapshot(
            panels: .init(trailingSurfaceID: tabIDs[0], trailingTabs: tabIDs),
            browser: BrowserPreviewPreferences(address: "https://0.test/", pages: pages),
            panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision)
        let state = TaskWorkspaceStore(repository: repository).state(for: task)
        XCTAssertEqual(Navigation.browserKeys(in: state.panels).count,
                       TaskSurfaceNavigationProjection.maxTabsPerKind,
                       "browser tabs beyond the limit are trimmed like file tabs")
    }

    static func icon(_ color: NSColor) -> Data {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            NSColor.white.setFill()
            NSRect(x: 8, y: 13, width: 16, height: 6).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}
