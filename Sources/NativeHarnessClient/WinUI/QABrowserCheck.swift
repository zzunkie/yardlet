import Foundation

@MainActor
final class QABrowserCheck {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["YARDLET_QA_BROWSER_CHECK"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
    }

    private static var running: QABrowserCheck?
    private let folder: URL
    private let client: BrowserHostClient
    private let session = UUID()
    private var failures = 0
    private var events: [(tab: BrowserTabID, event: BrowserHostEvent)] = []

    static func runIfAsked() {
        guard let folder else { return }
        guard AppBrowser.isAvailable else { return QAEventLog.shared.write("browser check: no WebView2 Runtime") }
        let check = QABrowserCheck(folder: folder)
        running = check
        Task {
            await check.run()
            QAEventLog.shared.write("browser check: done, \(check.failures) failed")
        }
    }

    private init(folder: URL) {
        self.folder = folder
        client = AppBrowser.shared.client
        client.onTabEvent = { [weak self] tab, event in self?.events.append((tab.id, event)) }
    }

    private static let first = """
        <!doctype html><meta charset="utf-8"><title>첫 페이지</title>
        <link rel="icon" href="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'><rect width='16' height='16' fill='red'/></svg>">
        <body style="font:20px 'Segoe UI';background:#eef"><h1>word word word</h1>
        <button style="position:absolute;left:100px;top:200px;width:200px;height:60px" onclick="clicks++;this.textContent=clicks">0</button>
        <button style="position:absolute;left:100px;top:300px;width:200px;height:60px" onclick="opened=window.open('second.html')">open</button>
        <a style="position:absolute;left:100px;top:400px;width:200px;height:60px;display:block" href="mailto:someone@example.com">mail</a>
        <a style="position:absolute;left:100px;top:500px;width:200px;height:60px;display:block" download="note.txt" href="data:text/plain,hello">file</a>
        <script>var clicks=0,opened=null;console.log('first page')</script>
        """

    private static let second = """
        <!doctype html><meta charset="utf-8"><title>Second page</title><body>second<input id="field">
        <script>addEventListener('beforeunload',event=>{event.preventDefault();event.returnValue=''})</script>
        """

    private func run() async {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(Self.first.utf8).write(to: folder.appending(path: "first.html"))
            try Data(Self.second.utf8).write(to: folder.appending(path: "second.html"))
            let kept = folder.appending(path: "files", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
            try Data([0, 1, 2, 3]).write(to: kept.appending(path: "note.bin"))
            let tab = try client.openTab(forSession: session, url: folder.appending(path: "first.html").absoluteString,
                                         viewport: BrowserViewport(width: 1000, height: 700, scale: 1))
            await loads(tab)
            await answersDevTools(tab)
            await opensWindows(tab)
            await asks(tab)
            await zoomsAndFinds(tab)
            await QABrowserWheelCheck(client: client, folder: folder) { [weak self] in self?.report($0, $1, $2) }.run()
            await downloads(tab)
            await refuses(tab)
            await separatesProfiles()
            await deletesAProfile()
            await QABrowserCookieCheck(client: client, folder: folder) { [weak self] in self?.report($0, $1, $2) }.run()
            await closes(tab)
            await QABrowserAgentCheck(client: client, folder: folder) { [weak self] in self?.report($0, $1, $2) }.run()
            if let pages = QABrowserVaultCheck.pages {
                await QABrowserVaultCheck(base: pages, client: client) { [weak self] in self?.report($0, $1, $2) }.run()
            }
            await recovers(tab)
            await QABrowserMemoryCheck(client: client, folder: folder) { [weak self] in self?.report($0, $1, $2) }.run()
            await startsAgain()
        } catch {
            report("the check ran", false, "\(error)")
        }
    }

    private func report(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        QAEventLog.shared.write("browser check: \(passed ? "ok" : "FAILED") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
    }

    private func wait(_ seconds: Double = 8, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private func value(_ expression: String, in tab: BrowserTab, gesture: Bool = false) async -> String {
        do {
            let answer = try await tab.devTools.send("Runtime.evaluate", [
                "expression": .string("(async()=>String(await (\(expression))))()"), "awaitPromise": .bool(true), "userGesture": .bool(gesture),
                "returnByValue": .bool(true)
            ], timeout: .seconds(8))
            return answer["result"]?["value"]?.stringValue ?? "\(answer)"
        } catch {
            return "\(error)"
        }
    }

    private func click(_ x: Int64, _ y: Int64, in tab: BrowserTab) async {
        for kind in ["mousePressed", "mouseReleased"] {
            _ = try? await tab.devTools.send("Input.dispatchMouseEvent", [
                "type": .string(kind), "x": .integer(x), "y": .integer(y), "button": .string("left"), "clickCount": .integer(1)
            ], timeout: .seconds(8))
        }
    }

    private func loads(_ tab: BrowserTab) async {
        let loaded = await wait(20) { tab.title == "첫 페이지" && !tab.isLoading && tab.favicon?.isEmpty == false }
        report("a page opens", loaded, "\(tab.title), \(tab.currentURL ?? "no address"), icon \(tab.favicon?.count ?? 0) bytes, "
               + "\(client.hostEngine ?? "no engine") \(tab.openFailure?.message ?? "")")
        let order = events.compactMap { item -> String? in
            switch item.event {
            case .opened: "opened"
            case .loading(_, let isLoading, _, _): isLoading ? "loading" : "stopped"
            case .address: "address"
            case .newDocument: "document"
            case .loadEnd: "loaded"
            case .loadError: "failed"
            default: nil
            }
        }
        report("its events come in order", order == ["opened", "loading", "address", "document", "loaded", "stopped"],
               order.joined(separator: " "))
    }

    private func answersDevTools(_ tab: BrowserTab) async {
        for method in ["Page.enable", "Runtime.enable"] { _ = try? await tab.devTools.send(method, timeout: .seconds(8)) }
        await click(200, 230, in: tab)
        let clicks = await value("clicks", in: tab), size = await value("innerWidth+'x'+innerHeight+' '+document.visibilityState", in: tab)
        report("a page out of sight takes a click", clicks == "1", "\(clicks) clicks, \(size)")
        report("it has the size asked for", size == "1000x700 visible", size)
        _ = await value("console.log('checked')", in: tab)
        let logged = await wait(3) { tab.devTools.events.contains { $0.method == "Runtime.consoleAPICalled" } }
        report("DevTools events arrive", logged, "\(tab.devTools.events.count) events")
        do {
            _ = try await tab.devTools.send("DOM.describeNode", ["backendNodeId": .integer(999_999_999)], timeout: .seconds(8))
            report("a failed DevTools call says so", false)
        } catch {
            report("a failed DevTools call says so", true, "\(error.localizedDescription)")
        }
        let picture = try? await tab.devTools.send("Page.captureScreenshot", ["format": .string("png")], timeout: .seconds(8))
        let png = picture?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }
        try? png?.write(to: folder.appending(path: "first.png"))
        report("a page out of sight is drawn", (png?.count ?? 0) > 4_000, "\(png?.count ?? 0) bytes")
    }

    private func opensWindows(_ tab: BrowserTab) async {
        await click(200, 330, in: tab)
        var opened: BrowserTab? { client.tabs(forSession: session).last { $0 !== tab } }
        let arrived = await wait { opened?.title == "Second page" }
        let opener = if let opened { await value("window.opener !== null", in: opened) } else { "none" }
        report("a page's new window is a tab", arrived && opener == "true",
               "\(client.tabs(forSession: session).count) tabs, opener \(opener), \(opened?.currentURL ?? "")")
        if let opened { client.closeTab(opened) }
        let answer = await value("window.open('second.html') === null", in: tab)
        let blocked = await wait(3) { tab.blockedPopupRequests.count == 1 }
        report("a window nobody asked for is held back", blocked && answer == "true", "null \(answer), \(tab.blockedPopups)")
        if let popup = tab.blockedPopupRequests.first { client.openBlockedPopup(popup, from: tab) }
        report("it opens when the person asks", await wait { opened?.title == "Second page" }, "\(opened?.title ?? "none")")
        if let opened { client.closeTab(opened) }
        client.setPopupsAllowed(true, for: tab)
        _ = await wait(2) { tab.popupsAllowed }
        report("a file has no site to allow", !AppBrowser.shared.choices.allowsPopups(from: tab.currentURL ?? "", profile: nil))
    }

    private func asks(_ tab: BrowserTab) async {
        let answer = Task { await value("confirm('계속할까요?')", in: tab) }
        let asked = await wait { tab.javaScriptDialog != nil }
        if let dialog = tab.javaScriptDialog {
            tab.send(.javaScriptDialogResult(tab: tab.id, dialog: dialog.id, accepted: true, text: nil))
        }
        let accepted = await answer.value
        report("a page's question waits for its answer", asked && accepted == "true", accepted)
        let place = Task {
            await value("new Promise(done=>navigator.geolocation.getCurrentPosition(()=>done('found'),error=>done(error.code)))", in: tab)
        }
        let prompted = await wait { tab.permissionPrompt != nil }
        let wanted = tab.permissionPrompt?.permissions.joined() ?? "none"
        tab.answerPermission(.dismiss)
        let code = await place.value
        report("a permission waits for its answer", prompted && wanted == "geolocation" && code == "1", "\(wanted), \(code)")
        await click(200, 430, in: tab)
        let mail = await wait(4) {
            events.contains { if case .externalAppHandled(_, let url, _, _) = $0.event { url.hasPrefix("mailto:") } else { false } }
        }
        report("a mail link goes to Windows", mail && tab.title == "첫 페이지", tab.externalAppQuestion?.app ?? "no question")
    }

    private func zoomsAndFinds(_ tab: BrowserTab) async {
        tab.send(.zoom(tab: tab.id, action: .zoomIn))
        tab.send(.zoom(tab: tab.id, action: .zoomIn))
        _ = await wait(2) { tab.zoomPercent == 125 }
        try? await Task.sleep(for: .milliseconds(200))
        let zoomed = await value("innerWidth+'x'+innerHeight", in: tab)
        tab.send(.zoom(tab: tab.id, action: .reset))
        try? await Task.sleep(for: .milliseconds(200))
        let plain = await value("innerWidth+'x'+innerHeight", in: tab)
        report("a page zooms", zoomed == "800x560" && plain == "1000x700" && tab.zoomPercent == 100, "\(zoomed), then \(plain)")
        tab.send(.find(tab: tab.id, text: "word", forward: true, matchCase: false, findNext: false))
        var found: BrowserFindResult? {
            events.last { if case .findResult = $0.event { true } else { false } }
                .flatMap { if case .findResult(_, let result) = $0.event { result } else { nil } }
        }
        let first = await wait(4) { found?.matches == 3 && found?.activeMatch == 1 }
        tab.send(.find(tab: tab.id, text: "word", forward: true, matchCase: false, findNext: true))
        let next = await wait(4) { found?.activeMatch == 2 }
        report("a page is searched", first && next, "\(found.map { "\($0.activeMatch) of \($0.matches)" } ?? "none")")
        tab.send(.stopFinding(tab: tab.id, clearSelection: true))
    }

    private func downloads(_ tab: BrowserTab) async {
        await click(200, 530, in: tab)
        var last: BrowserDownload? {
            events.last { if case .download = $0.event { true } else { false } }
                .flatMap { if case .download(_, let download) = $0.event { download } else { nil } }
        }
        let finished = await wait { last?.state == .completed }
        let text = last.flatMap { try? String(contentsOf: URL(filePath: $0.path), encoding: .utf8) }
        report("a file is downloaded", finished && text == "hello", "\(last?.path ?? "none")")
        report("the page stays", tab.title == "첫 페이지" && !tab.isLoading, tab.currentURL ?? "")
        let mark = events.count
        tab.send(.navigate(tab: tab.id, url: folder.appending(path: "files/note.bin").absoluteString))
        let took = await wait { events[mark...].contains { if case .download(_, let download) = $0.event { download.state == .completed } else { false } } }
        _ = await wait(3) { !tab.isLoading }
        let failures = events[mark...].compactMap { item -> Int? in
            if case .loadError(_, _, let code, _) = item.event { code } else { nil }
        }
        report("an address that is a file to keep is no failed page", took && failures.allSatisfy { $0 == -3 } && tab.title == "첫 페이지",
               "\(failures), \(last?.state.rawValue ?? "none") \(last?.path ?? ""), \(tab.title)")
    }

    private func refuses(_ tab: BrowserTab) async {
        let mark = events.count
        func reached(_ matches: (BrowserHostEvent) -> Bool) -> Bool { events[mark...].contains { matches($0.event) } }
        _ = try? await tab.devTools.send("Page.navigate", ["url": .string("edge://version")], timeout: .seconds(8))
        let blocked = await wait(4) { reached { if case .navigationBlocked = $0 { true } else { false } } }
        report("a page of the browser's own is refused", blocked, tab.currentURL ?? "")
        tab.send(.navigate(tab: tab.id, url: "http://127.0.0.1:9/nothing"))
        let failed = await wait(15) { reached { if case .loadError = $0 { true } else { false } } && !tab.isLoading }
        let error = events[mark...].compactMap { item -> String? in
            if case .loadError(_, let url, let code, let message) = item.event { "\(url) \(code) \(message)" } else { nil }
        }
        report("a page that does not answer says so", failed && tab.currentURL == "http://127.0.0.1:9/nothing",
               "\(error.joined(separator: ", ")), now \(tab.currentURL ?? "")")
        tab.send(.navigation(tab: tab.id, action: .back))
        report("back leads to the page before", await wait { tab.title == "첫 페이지" && !tab.isLoading }, tab.currentURL ?? "")
    }

    private func separatesProfiles() async {
        let profiles = AppBrowser.shared.profiles, page = folder.appending(path: "first.html").absoluteString
        let shared = UUID(), other = UUID()
        profiles.choose(.temporary, for: other)
        let size = BrowserViewport(width: 800, height: 600, scale: 1)
        guard let one = try? client.openTab(forSession: shared, url: page, viewport: size),
              let two = try? client.openTab(forSession: other, url: page, viewport: size) else {
            return report("a task's own profile is separate", false)
        }
        _ = await wait { !one.title.isEmpty && !two.title.isEmpty && !one.isLoading && !two.isLoading }
        _ = await value("localStorage.setItem('who','shared')", in: one)
        let same = await value("localStorage.getItem('who')", in: one), apart = await value("localStorage.getItem('who')", in: two)
        report("a task's own profile is separate", same == "shared" && apart == "null", "\(same), \(apart)")
        client.closeTabs(forSession: shared)
        client.closeTabs(forSession: other)
    }

    private func deletesAProfile() async {
        let profiles = AppBrowser.shared.profiles, task = UUID()
        guard let made = profiles.addNamedProfile(name: "검사") else { return report("a profile is made", false) }
        profiles.choose(.named(made.id), for: task)
        guard let old = try? client.openTab(forSession: task, url: folder.appending(path: "first.html").absoluteString,
                                            viewport: BrowserViewport(width: 800, height: 600, scale: 1)) else {
            return report("a page opens in a named profile", false)
        }
        _ = await wait { !old.title.isEmpty && !old.isLoading }
        let apart = await value("localStorage.getItem('who')", in: old)
        AppBrowser.shared.removeNamedProfile(made.id)
        var now: BrowserTab? { client.tabs(forSession: task).first }
        let moved = await wait(12) { now !== old && now?.title.isEmpty == false && now?.isLoading == false }
        let who = if let now { await value("localStorage.getItem('who')", in: now) } else { "no tab" }
        report("a deleted profile's tabs move to the shared one", apart == "null" && moved && who == "shared",
               "\(apart), then \(who), \(now?.crash?.status ?? "no crash")")
        client.closeTabs(forSession: task)
    }

    private func closes(_ tab: BrowserTab) async {
        guard let leaving = try? client.newTab(forSession: session, url: folder.appending(path: "second.html").absoluteString,
                                               viewport: BrowserViewport(width: 800, height: 600, scale: 1), select: true) else {
            return report("a page is asked before it closes", false)
        }
        _ = await wait { leaving.title == "Second page" && !leaving.isLoading }
        _ = await value("document.getElementById('field').focus()", in: leaving, gesture: true)
        _ = try? await leaving.devTools.send("Input.insertText", ["text": .string("한글")], timeout: .seconds(8))
        let typed = await value("document.getElementById('field').value", in: leaving)
        client.requestClose(leaving)
        let asked = await wait(4) { leaving.closeQuestion != nil }
        if let question = leaving.closeQuestion {
            leaving.send(.javaScriptDialogResult(tab: leaving.id, dialog: question.id, accepted: false, text: nil))
        }
        try? await Task.sleep(for: .milliseconds(300))
        let stayed = !leaving.isClosed && client.tabs(forSession: session).contains { $0 === leaving }
        client.requestClose(leaving)
        _ = await wait(4) { leaving.closeQuestion != nil }
        if let question = leaving.closeQuestion {
            leaving.send(.javaScriptDialogResult(tab: leaving.id, dialog: question.id, accepted: true, text: nil))
        }
        let gone = await wait(4) { !client.tabs(forSession: session).contains { $0 === leaving } }
        report("a page is asked before it closes", asked && stayed && gone && typed == "한글",
               "asked \(asked), stayed \(stayed), gone \(gone), typed \(typed)")
        report("the other tab is still there", client.tabs(forSession: session).contains { $0 === tab })
    }

    private func recovers(_ tab: BrowserTab) async {
        let crash = Task { try? await tab.devTools.send("Page.crash", timeout: .seconds(2)) }
        let crashed = await wait(6) { tab.crash != nil }
        let status = tab.crash.map { "\($0.status) \($0.code)" } ?? "none"
        _ = await crash.value
        tab.send(.navigation(tab: tab.id, action: .reload))
        let back = await wait(10) { tab.crash == nil && !tab.isLoading }
        let title = await value("document.title", in: tab)
        report("a crashed page loads again", crashed && back && title == "첫 페이지", "\(status), \(title)")
    }

    private func startsAgain() async {
        client.shutdownHost()
        let ended = await wait(4) { !client.isHostRunning }
        let tab = try? client.restoreTabs(forSession: session, viewport: BrowserViewport(width: 900, height: 600, scale: 1))
        let back = await wait(20) { tab?.title == "첫 페이지" && tab?.isLoading == false }
        report("the browser ends and starts again", ended && back, "\(client.lastTermination ?? "running"), \(tab?.title ?? "none")")
        client.closeTabs(forSession: session)
        client.shutdownHost()
    }
}
