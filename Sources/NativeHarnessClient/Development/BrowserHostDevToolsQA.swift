#if DEBUG
import AppKit
import CoreImage
import Foundation
import YardletAgentTools

@MainActor
final class BrowserHostDevToolsQA {
    private let output: URL
    private let base: String
    private let session: UUID
    private var record: [String: JSONValue] = [:]
    private var checks: [JSONValue] = []
    private var client: BrowserHostClient { MacBrowserHost.shared.client }
    private var broker: AgentToolBroker { MacAgentToolService.shared.broker }
    private var token = ""

    init(output: URL, base: String, panelSession: UUID) {
        self.output = output
        self.base = base
        session = panelSession
    }

    func run() async {
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))
        guard let controller = await openPanel(), let tab = controller.tab else { return await finish() }
        controller.addressInput = base + "devtools"
        controller.submitAddress()
        let loaded = await waitUntil(.seconds(15)) { controller.title == "DevTools QA" && tab.isLoading == false }
        check("the panel shows the QA page", loaded, "title \(controller.title)")
        let state = await prepareState(tab)
        check("the page holds a mark, a scroll position and a typed value", state != nil, state ?? "none")
        await agentNetwork(tab)
        await devTools(controller, tab)
        await popOut(controller, tab, state: state)
        await devToolsFollowTabClose(tab)
        await finish()
    }

    private func prepareState(_ tab: BrowserTab) async -> String? {
        _ = await evaluate(tab, """
            window.__qaMark = window.__qaMark || String(Math.random()); \
            document.querySelector('#field').value = 'kept text'; \
            window.scrollTo(0, 900); 'ok'
            """)
        return await pageState(tab)
    }

    private func pageState(_ tab: BrowserTab) async -> String? {
        await evaluate(tab, "JSON.stringify([window.__qaMark || 'none', Math.round(window.scrollY), document.querySelector('#field').value, performance.getEntriesByType('navigation').length])")
    }

    private func devTools(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        let windowsBefore = hostWindowCount()
        controller.toggleDevTools()
        let opened = await waitUntil(.seconds(15)) { tab.hasDevToolsWindow && controller.hasDevToolsWindow }
        let counted = await waitUntil(.seconds(5)) { self.hostWindowCount() > windowsBefore }
        check("Developer tools: the panel menu opens a DevTools window for the tab", opened && counted,
              "open \(tab.hasDevToolsWindow), host windows \(windowsBefore) -> \(hostWindowCount())")
        try? await Task.sleep(for: .seconds(2))
        check("Developer tools: the window is not taken for a dialog that blocks the agent",
              client.chromiumWindows.isEmpty && client.chromiumWindows(forSession: session).isEmpty,
              "chromium windows \(client.chromiumWindows.map { "\($0.kind) \($0.title)" })")
        let log = hostLog()
        record["devtools-log"] = .string(log.split(separator: "\n").filter { $0.contains("devtools") }.suffix(6).joined(separator: " | "))
        check("Developer tools: the host logs the window for this tab", log.contains("devtools opened tab=\(tab.id)"),
              record["devtools-log"].map { "\($0)" } ?? "")

        let titled = await waitUntil(.seconds(15)) {
            self.hostLog().split(separator: "\n").contains { $0.contains("devtools window tab=\(tab.id) title=DevTools - ") && $0.contains("/devtools") }
        }
        let titles = hostLog().split(separator: "\n").filter { $0.contains("devtools window tab=\(tab.id)") }.suffix(2)
        check("Developer tools: the DevTools front end loads and names the inspected page in the window title", titled,
              titles.joined(separator: " | "))

        let menu = BrowserContextMenu(id: 0, x: 40, y: 120, items: [])
        let inspect = controller.contextMenuItems(for: menu).last
        check("Inspect Element: the page menu ends with it", inspect.map(\.title) == [L10n.string("Inspect Element")],
              "\(inspect.map(\.title))")
        inspect.first?.action?()
        try? await Task.sleep(for: .seconds(1))
        check("Inspect Element: an open DevTools window stays one window", hostWindowCount() == windowsBefore + 1 && tab.hasDevToolsWindow,
              "host windows \(hostWindowCount())")

        controller.toggleDevTools()
        let closed = await waitUntil(.seconds(10)) { !tab.hasDevToolsWindow && !controller.hasDevToolsWindow }
        let gone = await waitUntil(.seconds(5)) { self.hostWindowCount() == windowsBefore }
        check("Developer tools: toggling again closes the window", closed && gone, "host windows \(hostWindowCount())")

        let keyed = await pressDevToolsKey(controller)
        let reopened = await waitUntil(.seconds(15)) { tab.hasDevToolsWindow }
        check("Option-Command-I on the page opens DevTools", keyed && reopened, "handled \(keyed), open \(tab.hasDevToolsWindow)")
        _ = await pressDevToolsKey(controller)
        let keyClosed = await waitUntil(.seconds(10)) { !tab.hasDevToolsWindow }
        check("Option-Command-I again closes it", keyClosed, "open \(tab.hasDevToolsWindow)")
        let state = await pageState(tab)
        record["state-after-devtools"] = .string(state ?? "none")
    }

    private func agentNetwork(_ tab: BrowserTab) async {
        guard let launch = broker.agentToolServer(for: session, workspaceRoots: []) else {
            return check("the broker issues a task its tools", false, "no launch")
        }
        token = launch.environment[AgentToolEnvironment.token] ?? ""
        let first = await call(AgentToolCatalog.networkRequests, [:])
        check("browser_network_requests answers on a fresh tab", !first.isError, text(first))
        _ = await evaluate(tab, "go()")
        let selector = await call(AgentToolCatalog.waitFor, ["selector": .string("#late"), "visible": .bool(true)])
        check("browser_wait_for selector visible waits for the late element", !selector.isError, text(selector))
        let idle = await call(AgentToolCatalog.waitFor, ["networkIdle": .bool(true)])
        check("browser_wait_for networkIdle returns once the fetches settle", !idle.isError, text(idle))
        let invalid = await call(AgentToolCatalog.waitFor, ["selector": .string("p[")])
        check("browser_wait_for refuses an invalid selector at once", invalid.isError, text(invalid))
        let listed = await call(AgentToolCatalog.networkRequests, [:])
        let all = text(listed)
        record["network-requests"] = .string(all)
        check("browser_network_requests lists the page's fetches with status and hides the token",
              !listed.isError && all.contains("/devtools?api=1") && all.contains("/devtools-missing") && all.contains("404")
                && !all.contains("SECRET123"), all)
        let failed = await call(AgentToolCatalog.networkRequests, ["failedOnly": .bool(true)])
        check("failedOnly keeps only the failed request", text(failed).contains("/devtools-missing") && !text(failed).contains("api=1"),
              text(failed))
        broker.taskTurnEnded(session, keepsBrowserHandoffs: false)
    }

    private func call(_ tool: String, _ arguments: [String: ToolJSON]) async -> AgentToolResult {
        await broker.handle(AgentToolCall(token: token, session: session.uuidString, tool: tool, arguments: .object(arguments)))
    }

    private func text(_ result: AgentToolResult) -> String {
        result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    private func pressDevToolsKey(_ controller: BrowserHostPaneController) async -> Bool {
        guard let view = controller.view, let window = view.window else { return false }
        window.makeFirstResponder(view)
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "ˆ",
                                           charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34) else { return false }
        return window.performKeyEquivalent(with: event)
    }

    private func popOut(_ controller: BrowserHostPaneController, _ tab: BrowserTab, state: String?) async {
        let workspace = controller.workspace
        let mainWindow = controller.view?.window
        BrowserPopOutWindows.shared.popOut(
            BrowserPopOutRequest(session: session, workspace: workspace, client: client, workspaceURL: URL(filePath: NSTemporaryDirectory()),
                                 title: "QA", onPickElement: nil),
            style: BrowserPopOutStyle(interfaceScale: 1, colorTheme: MacColorTheme(), codeFont: YardletCodeFont(),
                                      dynamicTypeSize: .medium, openSettings: nil),
            from: controller.view?.window)
        let window = BrowserPopOutWindows.shared.window(for: session)
        let moved = await waitUntil(.seconds(10)) {
            guard let current = BrowserHostPaneController.current else { return false }
            return current !== controller && current.view?.window === window && current.tab === tab
        }
        let popped = BrowserHostPaneController.current
        let drawn = await waitUntil(.seconds(10)) { popped?.view?.viewSurface != nil }
        check("Pop out: a window of its own shows the same live tab", moved && drawn && workspace.isBrowserPoppedOut
                && controller.tab == nil,
              "moved \(moved), drawn \(drawn), popped \(workspace.isBrowserPoppedOut), side panel tab \(controller.tab?.id ?? -1)")
        let after = await pageState(tab)
        check("Pop out: the page did not reload and kept its scroll and typed value", after != nil && after == state,
              "before \(state ?? "-"), after \(after ?? "-")")
        save(popped?.view, as: "popped-out-page")
        if let content = window?.contentView, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appending(path: "popped-out-window.png"))
        }
        if let content = mainWindow?.contentView, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appending(path: "side-panel-while-popped-out.png"))
        }
        let agentRead = await evaluate(tab, "document.title")
        check("Pop out: the agent's DevTools calls still reach the tab", agentRead == "DevTools QA", agentRead ?? "none")

        if let popped, let firstKey = BrowserPopOutWindows.shownKey(in: workspace) {
            let added = workspace.openBrowserTab()
            let followed = await waitUntil(.seconds(10)) { added != nil && popped.key == added && popped.tab != nil }
            workspace.setPanels(TaskSurfaceNavigationProjection.showing("files", in: workspace.panels))
            if let added { workspace.closeSidePanelTabs([TaskSurfaceNavigationProjection.browserTabID(added)]) }
            let back = await waitUntil(.seconds(10)) { popped.key == firstKey && popped.tab === tab }
            check("Pop out: the window follows a new tab, and a closed tab while the side panel shows Files returns it to the "
                  + "remaining tab", followed && back, "followed \(followed), back \(back), key \(popped.key == firstKey)")
            workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.browserTabID(firstKey),
                                                                        in: workspace.panels))
        }
        if let popped {
            popped.toggleDevTools()
            let open = await waitUntil(.seconds(15)) { tab.hasDevToolsWindow }
            check("Pop out: DevTools opens from the window", open, "open \(tab.hasDevToolsWindow)")
            popped.closeDevTools()
            _ = await waitUntil(.seconds(10)) { !tab.hasDevToolsWindow }
        }

        BrowserPopOutWindows.shared.dock(session)
        let docked = await waitUntil(.seconds(10)) {
            guard let current = BrowserHostPaneController.current else { return false }
            return current !== popped && current.tab === tab && current.view?.window != nil && current.view?.window !== window
        }
        check("Dock back: the side panel shows the same tab again and the window is gone",
              docked && !workspace.isBrowserPoppedOut && BrowserPopOutWindows.shared.window(for: session) == nil && window?.isVisible != true,
              "docked \(docked), popped \(workspace.isBrowserPoppedOut)")
        let docked2 = await pageState(tab)
        check("Dock back: the page still did not reload", docked2 != nil && docked2 == state, "before \(state ?? "-"), after \(docked2 ?? "-")")
        save(BrowserHostPaneController.current?.view, as: "docked-page")

        guard let docking = BrowserHostPaneController.current else { return }
        BrowserPopOutWindows.shared.popOut(
            BrowserPopOutRequest(session: session, workspace: workspace, client: client, workspaceURL: URL(filePath: NSTemporaryDirectory()),
                                 title: "QA", onPickElement: nil),
            style: BrowserPopOutStyle(interfaceScale: 1, colorTheme: MacColorTheme(), codeFont: YardletCodeFont(),
                                      dynamicTypeSize: .medium, openSettings: nil),
            from: docking.view?.window)
        let second = BrowserPopOutWindows.shared.window(for: session)
        _ = await waitUntil(.seconds(10)) { BrowserHostPaneController.current?.view?.window === second }
        second?.performClose(nil)
        let closedBack = await waitUntil(.seconds(10)) {
            !workspace.isBrowserPoppedOut && BrowserHostPaneController.current?.tab === tab
                && BrowserHostPaneController.current?.view?.window !== second
        }
        let closedState = await pageState(tab)
        check("Closing the window docks the browser back with the tab intact", closedBack && closedState == state,
              "popped \(workspace.isBrowserPoppedOut), state \(closedState ?? "-")")
    }

    private func devToolsFollowTabClose(_ tab: BrowserTab) async {
        let windowsBefore = hostWindowCount()
        guard let controller = BrowserHostPaneController.current, controller.tab === tab else {
            return check("Closing a tab closes its DevTools window", false, "no panel on the tab")
        }
        controller.toggleDevTools()
        _ = await waitUntil(.seconds(15)) { tab.hasDevToolsWindow }
        _ = await waitUntil(.seconds(5)) { self.hostWindowCount() > windowsBefore }
        let opened = hostWindowCount()
        client.closeTab(tab)
        let gone = await waitUntil(.seconds(10)) { self.hostWindowCount() < opened && self.hostLog().contains("devtools closed tab=\(tab.id)") }
        check("Closing a tab closes its DevTools window", opened > windowsBefore && gone,
              "host windows \(windowsBefore) -> \(opened) -> \(hostWindowCount())")
    }

    private func hostWindowCount() -> Int {
        guard let pid = MacBrowserHost.shared.process?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        return list.filter { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return false }
            return (bounds["Width"] as? Double ?? 0) >= 300 && (bounds["Height"] as? Double ?? 0) >= 200
        }.count
    }

    private func hostLog() -> String {
        (try? String(contentsOf: MacBrowserHost.shared.paths.log, encoding: .utf8)) ?? ""
    }

    private func evaluate(_ tab: BrowserTab, _ expression: String) async -> String? {
        guard let answer = try? await tab.devTools.send("Runtime.evaluate", [
            "expression": .string(expression), "returnByValue": .bool(true)
        ], timeout: .seconds(5)), case .object(let fields) = answer, case .object(let result)? = fields["result"],
              case .string(let value)? = result["value"] else { return nil }
        return value
    }

    private func save(_ view: BrowserHostView?, as step: String) {
        guard let surface = view?.viewSurface else {
            record["\(step)-png"] = .string("no frame")
            return
        }
        let image = CIImage(ioSurface: surface)
        guard let picture = CIContext().createCGImage(image, from: image.extent) else { return }
        try? NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])?
            .write(to: output.appending(path: "\(step).png"))
    }

    private func openPanel() async -> BrowserHostPaneController? {
        let previous = BrowserHostPaneController.current
        NotificationCenter.default.post(name: BrowserHostQAFixture.openBrowserPanel, object: nil)
        guard await waitUntil(.seconds(10), { BrowserHostPaneController.current !== previous
                && BrowserHostPaneController.current?.view != nil && BrowserHostPaneController.current?.hasTab == true }),
              let controller = BrowserHostPaneController.current else {
            check("the task's browser panel opens", false, "no panel")
            return nil
        }
        return controller
    }

    private func waitUntil(_ timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String) {
        checks.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(String(detail.prefix(800)))]))
        write()
    }

    private func write() {
        record["checks"] = .array(checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(JSONValue.object(record)).write(to: output.appending(path: "result.json"), options: .atomic)
    }

    private func finish() async {
        write()
        try? "done".write(to: output.appending(path: "markers/finished"), atomically: true, encoding: .utf8)
        client.terminateHost()
        try? await Task.sleep(for: .seconds(1))
        endBrowserQA(checks: checks)
    }
}
#endif
