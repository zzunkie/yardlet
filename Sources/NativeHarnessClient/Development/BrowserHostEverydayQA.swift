#if DEBUG
import AppKit
import Foundation

/// QA for the panel's everyday browsing against the real browser host and the real panel, run by
/// `run-check.sh … --ui-fixture-browser-check-only=everyday` on the QA server's `/everyday` page: a link's address
/// shows at the lower left while the pointer is over it; a Command-click and a middle click on it open the link in a tab
/// behind; the page's menu says what it is on (the link, the image, the selection) without View Source; zooming shows
/// in the address field and resets; a reload ignoring the cache loads the page again; Match Case finds fewer matches;
/// and the panel's keys act from its address field. The page's menu is caught before the panel would show it, so no
/// real menu opens. Checks land in `result.json`.
@MainActor
final class BrowserHostEverydayQA {
    private let output: URL
    private let base: String
    private let session: UUID
    private var record: [String: JSONValue] = [:]
    private var checks: [JSONValue] = []
    private var client: BrowserHostClient { MacBrowserHost.shared.client }

    init(output: URL, base: String, panelSession: UUID) {
        self.output = output
        self.base = base
        session = panelSession
    }

    func run() async {
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))
        guard let controller = await openPanel(), let tab = controller.tab else { return await finish() }
        controller.addressInput = base + "everyday"
        controller.submitAddress()
        let loaded = await waitUntil(.seconds(15)) { controller.title == "Everyday" && tab.isLoading == false }
        check("the panel shows the everyday page", loaded, "title \(controller.title)")
        try? await Task.sleep(for: .milliseconds(500))
        await hover(controller, tab)
        await newTabClicks(controller, tab)
        await contextMenus(controller, tab)
        await zoom(controller, tab)
        await drawn(controller, tab)
        await hardReload(controller, tab)
        await matchCase(controller, tab)
        await panelKeys(controller, tab)
        await finish()
    }

    /// The link's address shows while the pointer is over it, and goes when it leaves.
    private func hover(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        mouse(tab, .move, x: 50, y: 30)
        let shown = await waitUntil(.seconds(5)) { controller.statusText?.hasSuffix("/second?everyday") == true }
        check("hover: the link's address shows at the lower left", shown, controller.statusText ?? "none")
        mouse(tab, .move, x: 600, y: 400)
        let gone = await waitUntil(.seconds(5)) { controller.statusText == nil }
        check("hover: it goes when the pointer leaves the link", gone, controller.statusText ?? "none")
    }

    /// A Command-click and a middle click open the link in a new tab behind; the page stays where it was.
    private func newTabClicks(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        for (name, button, modifiers) in [("Command-click", BrowserMouseButton.left, BrowserModifiers.command),
                                          ("middle click", .middle, [])] {
            let before = client.tabs(forSession: session).map(\.id)
            mouse(tab, .down, x: 50, y: 30, button: button, modifiers: modifiers)
            mouse(tab, .up, x: 50, y: 30, button: button, modifiers: modifiers)
            let opened = await waitUntil(.seconds(10)) { self.client.tabs(forSession: self.session).count > before.count }
            let added = client.tabs(forSession: session).filter { !before.contains($0.id) }
            _ = await waitUntil(.seconds(10)) { added.first?.currentURL?.hasSuffix("/second?everyday") == true }
            check("\(name): the link opens in a new tab behind",
                  opened && added.first?.currentURL?.hasSuffix("/second?everyday") == true && controller.tab === tab
                    && tab.currentURL?.hasSuffix("/everyday") == true,
                  "new \(added.map { $0.currentURL ?? "-" }), shown \(controller.tab?.currentURL ?? "-"), page \(tab.currentURL ?? "-")")
            added.forEach { client.closeTab($0) }
            _ = await waitUntil(.seconds(5)) { self.client.tabs(forSession: self.session).count == before.count }
        }
        // A web page's link to a local file opens no tab, as Chromium keeps web pages from local files.
        let before = client.tabs(forSession: session).count
        mouse(tab, .down, x: 450, y: 30, button: .left, modifiers: .command)
        mouse(tab, .up, x: 450, y: 30, button: .left, modifiers: .command)
        let leaked = await waitUntil(.seconds(3)) { self.client.tabs(forSession: self.session).count > before }
        check("Command-click: a web page's file: link opens no tab", !leaked && tab.currentURL?.hasSuffix("/everyday") == true,
              "tabs \(client.tabs(forSession: session).map { $0.currentURL ?? "-" })")
    }

    /// The page's menu on the link, on the image, on selected text and on the page; each is answered with nothing
    /// chosen, as a menu the person closes is.
    private func contextMenus(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        let handler = tab.eventHandler
        var menu: BrowserContextMenu?
        tab.eventHandler = { event in
            if case .contextMenu(_, let shown) = event {
                menu = shown
                tab.send(.contextMenuResult(tab: tab.id, menu: shown.id, commandID: nil))
            } else {
                handler?(event)
            }
        }
        defer { tab.eventHandler = handler }
        func rightClick(_ x: Double, _ y: Double) async -> BrowserContextMenu? {
            menu = nil
            mouse(tab, .down, x: x, y: y, button: .right, modifiers: .rightButton)
            mouse(tab, .up, x: x, y: y, button: .right)
            _ = await waitUntil(.seconds(5)) { menu != nil }
            return menu
        }
        func describe(_ menu: BrowserContextMenu?) -> String {
            guard let menu else { return "no menu" }
            let items = BrowserContextMenuEntry.entries(for: menu).map { entry -> String in
                switch entry {
                case .page(let item): item.title
                case .reload: "(Reload)"
                case .separator: "-"
                }
            }
            let extras = controller.contextMenuItems(for: menu)
            return "link \(menu.linkURL ?? "-"), source \(menu.sourceURL ?? "-"), image \(menu.isImage ?? false), "
                + "selection \(menu.selectionText ?? "-"); page \(items); ours \((extras.leading + extras.following).map(\.title))"
        }
        let onLink = await rightClick(50, 30)
        record["menu-link"] = .string(describe(onLink))
        // The right click selects the link's word, as on the Mac it does: Copy and a search come too, as in Chrome.
        let pageCommands: Set<Int> = [100, 101, 102, 131, 132]
        check("menu on a link: Open Link in New Tab and Copy Link Address, no page navigation",
              onLink.map { Array(BrowserPageMenuAction.actions(for: $0, pageURL: tab.currentURL).prefix(2)) == [
                  .openLinkInNewTab(base + "second?everyday"), .copyLinkAddress(base + "second?everyday")] } == true
                && onLink.map { BrowserContextMenuEntry.entries(for: $0).allSatisfy { entry in
                    if case .page(let item) = entry { !pageCommands.contains(item.commandID ?? 0) } else { entry != .reload }
                } } == true, describe(onLink))
        check("menu titles carry no mnemonic", onLink?.items.allSatisfy { !$0.title.contains("(") } == true, describe(onLink))
        let onImage = await rightClick(50, 110)
        record["menu-image"] = .string(describe(onImage))
        check("menu on an image: open, save and copy the image",
              onImage.map { BrowserPageMenuAction.actions(for: $0, pageURL: tab.currentURL) == [
                  .openImageInNewTab(base + "icon-green.png"), .saveImage(base + "icon-green.png"),
                  .copyImage(base + "icon-green.png")] } == true, describe(onImage))
        let onPage = await rightClick(600, 400)
        record["menu-page"] = .string(describe(onPage))
        let entries = onPage.map(BrowserContextMenuEntry.entries(for:)) ?? []
        check("menu on the page: Back, Forward, Reload, no View Source",
              entries.contains(.reload) && !entries.contains { if case .page(let item) = $0 { item.commandID == 132 } else { false } }
                && !(onPage?.items.isEmpty ?? true), describe(onPage))
        _ = try? await tab.devTools.send("Runtime.evaluate", [
            "expression": .string("getSelection().selectAllChildren(document.querySelector('p')); 'ok'")
        ], timeout: .seconds(5))
        let onSelection = await rightClick(60, 190)
        record["menu-selection"] = .string(describe(onSelection))
        check("menu on selected text: Search Google for it after Copy",
              onSelection.map { BrowserPageMenuAction.actions(for: $0, pageURL: tab.currentURL) == [.searchWeb("Yardlet yardlet YARDLET")] } == true,
              describe(onSelection))
        _ = try? await tab.devTools.send("Runtime.evaluate", ["expression": .string("getSelection().removeAllRanges(); 'ok'")],
                                         timeout: .seconds(5))
    }

    /// Zooming in shows the zoom in the address field; resetting takes it away.
    private func zoom(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        tab.send(.zoom(tab: tab.id, action: .zoomIn))
        let zoomed = await waitUntil(.seconds(5)) { controller.zoomPercent == 110 }
        check("zoom: the address field shows 110%", zoomed, "\(controller.zoomPercent)%")
        controller.resetZoom()
        let reset = await waitUntil(.seconds(5)) { controller.zoomPercent == 100 }
        check("zoom: its button resets the page to 100%", reset, "\(controller.zoomPercent)%")
    }

    /// The panel as drawn with the page zoomed, the find bar's Match Case on and a link's address at the lower left,
    /// as `panel.png`, for the record.
    private func drawn(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        tab.send(.zoom(tab: tab.id, action: .zoomIn))
        controller.isFindVisible = true
        controller.findText = "yardlet"
        controller.toggleFindMatchesCase()
        _ = await waitUntil(.seconds(5)) { controller.zoomPercent == 110 && controller.findResult != nil }
        mouse(tab, .move, x: 50, y: 33)
        _ = await waitUntil(.seconds(5)) { controller.statusText != nil }
        try? await Task.sleep(for: .seconds(1))
        if let content = controller.view?.window?.contentView,
           let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appending(path: "panel.png"))
        }
        check("drawn: the zoom, Match Case and the link's address are shown together",
              controller.zoomPercent == 110 && controller.findMatchesCase && controller.statusText != nil,
              "\(controller.zoomPercent)% case \(controller.findMatchesCase) status \(controller.statusText ?? "none")")
        mouse(tab, .move, x: 600, y: 400)
        controller.toggleFindMatchesCase()
        controller.closeFind()
        controller.resetZoom()
        _ = await waitUntil(.seconds(5)) { controller.zoomPercent == 100 && controller.statusText == nil }
    }

    /// Shift-Command-R loads the page again.
    private func hardReload(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        var loads = 0
        _ = tab.addEventObserver { if case .loading(_, true, _, _) = $0 { loads += 1 } }
        controller.navigate(.reloadIgnoringCache)
        let reloaded = await waitUntil(.seconds(10)) { loads > 0 && tab.isLoading == false && controller.title == "Everyday" }
        check("reload ignoring the cache loads the page again", reloaded, "loads \(loads)")
    }

    /// Match Case keeps to the matches of the same case.
    private func matchCase(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        controller.isFindVisible = true
        controller.findText = "yardlet"
        controller.findTextChanged()
        let any = await waitUntil(.seconds(5)) { controller.findResult?.matches == 3 }
        controller.toggleFindMatchesCase()
        let same = await waitUntil(.seconds(5)) { controller.findResult?.matches == 1 }
        check("find: Match Case finds only the same case", any && same, "matches \(controller.findResult?.matches ?? -1)")
        controller.findAgain(backward: true)
        try? await Task.sleep(for: .milliseconds(300))
        controller.toggleFindMatchesCase()
        controller.closeFind()
    }

    /// From the address field, Command-T opens a tab in the panel instead of going on to the window's menu.
    private func panelKeys(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        guard let view = controller.view, let window = view.window else { return check("keys: the panel's window", false, "none") }
        controller.isEditingAddress = true
        let focused = await waitUntil(.seconds(5)) {
            controller.isPanelControlFocused && (window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        let firstKey = controller.key
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "t",
                                     charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17)
        let handled = event.map { window.performKeyEquivalent(with: $0) } ?? false
        let opened = await waitUntil(.seconds(5)) { controller.key != firstKey }
        check("keys: Command-T in the address field opens a tab in the panel", focused && handled && opened,
              "focused \(focused), handled \(handled), new tab \(opened)")
    }

    // MARK: Support

    private func mouse(_ tab: BrowserTab, _ kind: BrowserMouseInput.Kind, x: Double, y: Double,
                       button: BrowserMouseButton? = nil, modifiers: BrowserModifiers = []) {
        var modifiers = modifiers
        if kind == .down, button == .left { modifiers.insert(.leftButton) }
        if kind == .down, button == .middle { modifiers.insert(.middleButton) }
        tab.send(.mouse(tab: tab.id, input: BrowserMouseInput(kind: kind, x: x, y: y, button: button, modifiers: modifiers)))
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
