import XCTest
@testable import NativeHarnessClient

final class BrowserHostProtocolTests: XCTestCase {
    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testCommandsUseTheSingleKeyWireShape() throws {
        XCTAssertEqual(try json(BrowserHostCommand.mouse(tab: 3, input: BrowserMouseInput(
            kind: .down, x: 10, y: 20.5, button: .left, clickCount: 2, modifiers: [.shift, .leftButton]
        ))), #"{"mouse":{"input":{"button":"left","clickCount":2,"kind":"down","modifiers":18,"x":10,"y":20.5},"tab":3}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.shutdown), #"{"shutdown":{}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.close(tab: 1)), #"{"close":{"tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.contextMenuResult(tab: 1, menu: 4, commandID: nil)),
                       #"{"contextMenuResult":{"menu":4,"tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.navigation(tab: 1, action: .reloadIgnoringCache)),
                       #"{"navigation":{"action":"reloadIgnoringCache","tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.print(tab: 1)), #"{"print":{"tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.copyImage(tab: 1, url: "https://a.test/i.png")),
                       #"{"copyImage":{"tab":1,"url":"https://a.test/i.png"}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.saveURL(tab: 1, url: "https://a.test/i.png")),
                       #"{"saveURL":{"tab":1,"url":"https://a.test/i.png"}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.composition(tab: 2, composition: .set(
            text: "한글", underlines: [BrowserCompositionUnderline(range: BrowserTextRange(location: 0, length: 2), isThick: false)],
            selection: BrowserTextRange(location: 2, length: 0), replacement: nil
        ))), #"{"composition":{"composition":{"set":{"selection":{"length":0,"location":2},"text":"한글","underlines":[{"isThick":false,"range":{"length":2,"location":0}}]}},"tab":2}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.composition(tab: 2, composition: .cancel)),
                       #"{"composition":{"composition":{"cancel":{}},"tab":2}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.open(tab: 1, url: "https://example.com", viewport: BrowserViewport(
            width: 400, height: 300, scale: 2, screenX: 10, screenY: 20
        ))), #"{"open":{"tab":1,"url":"https://example.com","viewport":{"height":300,"scale":2,"screenX":10,"screenY":20,"width":400}}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.open(tab: 2, url: "about:blank", viewport: BrowserViewport(
            width: 400, height: 300, scale: 2), profile: BrowserTabProfile(key: "task-b", seedFrom: "task-a"))),
            #"{"open":{"profile":{"key":"task-b","seedFrom":"task-a"},"tab":2,"url":"about:blank","viewport":{"height":300,"scale":2,"screenX":0,"screenY":0,"width":400}}}"#)
    }

    func testTheViewportCarriesTheDisplayRefreshRateOnlyWhenKnown() throws {
        XCTAssertEqual(try json(BrowserHostCommand.resize(tab: 1, viewport: BrowserViewport(
            width: 400, height: 300, scale: 2, screenX: 10, screenY: 20, framesPerSecond: 120
        ))), #"{"resize":{"tab":1,"viewport":{"framesPerSecond":120,"height":300,"scale":2,"screenX":10,"screenY":20,"width":400}}}"#)
        XCTAssertEqual(try json(BrowserViewport.offscreenDefault), #"{"height":800,"scale":2,"screenX":0,"screenY":0,"width":1280}"#,
                       "a panel-less tab leaves the engine's default rate")
        XCTAssertEqual(try JSONDecoder().decode(BrowserHostEvent.self, from: Data(#"{"hidden":{"tab":4}}"#.utf8)), .hidden(tab: 4))
        XCTAssertEqual(BrowserHostEvent.hidden(tab: 4).tab, 4)
    }

    func testTheViewportCarriesTheMonitorRectWhenOnScreen() throws {
        let viewport = BrowserViewport(
            width: 400, height: 300, scale: 2, screenX: 800, screenY: 100,
            screenRectX: 0, screenRectY: 0, screenRectW: 1920, screenRectH: 1080,
            availableRectX: 0, availableRectY: 25, availableRectW: 1920, availableRectH: 985
        )
        let encoded = try json(viewport)
        XCTAssert(encoded.contains(#""screenRectW":1920"#))
        XCTAssert(encoded.contains(#""availableRectY":25"#))
        let decoded = try JSONDecoder().decode(BrowserViewport.self, from: Data(encoded.utf8))
        XCTAssertEqual(decoded.screenRectW, 1920)
        XCTAssertEqual(decoded.screenRectH, 1080)
        XCTAssertEqual(decoded.availableRectY, 25)
        XCTAssertEqual(decoded.availableRectH, 985)

        let offscreen = BrowserViewport.offscreenDefault
        XCTAssertNil(offscreen.screenRectW, "a tab with no panel omits the monitor rect")
    }

    func testProductCommandsAndEventsKeepTheWireShape() throws {
        XCTAssertEqual(try json(BrowserHostCommand.zoom(tab: 1, action: .zoomIn)), #"{"zoom":{"action":"zoomIn","tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.fileDialogResult(tab: 1, dialog: 5, paths: nil)),
                       #"{"fileDialogResult":{"dialog":5,"tab":1}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.javaScriptDialogResult(tab: 1, dialog: 2, accepted: true, text: "x")),
                       #"{"javaScriptDialogResult":{"accepted":true,"dialog":2,"tab":1,"text":"x"}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.drag(tab: 1, input: BrowserDragInput(
            phase: .enter, x: 1, y: 2, files: ["/tmp/a"], operations: 1, modifiers: []
        ))), #"{"drag":{"input":{"files":["/tmp/a"],"modifiers":0,"operations":1,"phase":"enter","x":1,"y":2},"tab":1}}"#)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"javaScriptDialog":{"tab":3,"dialog":{"id":1,"kind":"prompt","message":"Name?","defaultPrompt":"x","origin":"https://a.test","isReload":false}}}"#.utf8)),
                       .javaScriptDialog(tab: 3, dialog: BrowserJavaScriptDialog(id: 1, kind: .prompt, message: "Name?",
                                                                                defaultPrompt: "x", origin: "https://a.test", isReload: false)))
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"download":{"tab":3,"download":{"id":7,"state":"completed","fileName":"a.txt","path":"/d/a.txt","receivedBytes":5,"totalBytes":5}}}"#.utf8)),
                       .download(tab: 3, download: BrowserDownload(id: 7, state: .completed, fileName: "a.txt", path: "/d/a.txt",
                                                                   receivedBytes: 5, totalBytes: 5)))
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"navigationBlocked":{"tab":3,"url":"chrome://version"}}"#.utf8)).tab, 3)
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"tooltip":{"tab":3}}"#.utf8)), .tooltip(tab: 3, text: nil))
        XCTAssertEqual(try json(BrowserHostCommand.requestClose(tab: 3)), #"{"requestClose":{"tab":3}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.allowExternalApp(tab: 3, origin: "https://zoom.us", scheme: "zoommtg")),
                       #"{"allowExternalApp":{"origin":"https://zoom.us","scheme":"zoommtg","tab":3}}"#)
        let external = try decoder.decode(BrowserHostEvent.self, from: Data(
            #"{"externalApp":{"tab":3,"request":{"url":"tel:+1","origin":"https://a.test","userGesture":true,"remembered":false}}}"#.utf8))
        XCTAssertEqual(external, .externalApp(tab: 3, request: BrowserExternalAppRequest(
            url: "tel:+1", origin: "https://a.test", userGesture: true, remembered: false)))
        XCTAssertEqual(external.tab, 3)
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"newDocument":{"tab":3,"url":"https://a.test/"}}"#.utf8)),
                       .newDocument(tab: 3, url: "https://a.test/"))
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"navigationRequest":{"tab":3}}"#.utf8)),
                       .navigationRequest(tab: 3))
        XCTAssertEqual(try json(BrowserHostCommand.prepareDemotion(tab: 3, urgent: false, allowAgentForm: true)),
                       #"{"prepareDemotion":{"allowAgentForm":true,"tab":3,"urgent":false}}"#)
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"demotionReady":{"tab":3}}"#.utf8)), .demotionReady(tab: 3))
        XCTAssertEqual(try json(BrowserHostCommand.releaseBrowser(tab: 3)), #"{"releaseBrowser":{"tab":3}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.discard(tab: 3, urgent: false)), #"{"discard":{"tab":3,"urgent":false}}"#)
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"discarded":{"tab":3}}"#.utf8)), .discarded(tab: 3))
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"editableField":{"tab":3,"kind":4,"focusMoved":true}}"#.utf8)),
                       .editableField(tab: 3, kind: BrowserEditableField.url.rawValue, focusMoved: true))
        XCTAssertEqual(try decoder.decode(BrowserHostEvent.self, from: Data(#"{"discardRefused":{"tab":3,"reason":"media"}}"#.utf8)),
                       .discardRefused(tab: 3, reason: "media"))
        XCTAssertEqual(try json(BrowserHostCommand.presentChromiumWindows(placements: [
            BrowserChromiumWindowPlacement(window: 7, frame: BrowserRect(x: 10, y: 20, width: 300, height: 200), above: 3),
            BrowserChromiumWindowPlacement(window: 8, above: 3)
        ])), #"{"presentChromiumWindows":{"placements":[{"above":3,"frame":{"height":200,"width":300,"x":10,"y":20},"window":7},{"above":3,"window":8}]}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.closeChromiumWindows(tabs: [4])), #"{"closeChromiumWindows":{"tabs":[4]}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.closeChromiumWindows(tabs: nil)), #"{"closeChromiumWindows":{}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.showDevTools(tab: 2, inspect: BrowserPoint(x: 40, y: 120),
                                                                over: BrowserRect(x: 10, y: 20, width: 300, height: 200))),
                       #"{"showDevTools":{"inspect":{"x":40,"y":120},"over":{"height":200,"width":300,"x":10,"y":20},"tab":2}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.showDevTools(tab: 2, inspect: nil, over: nil)), #"{"showDevTools":{"tab":2}}"#)
        XCTAssertEqual(try json(BrowserHostCommand.closeDevTools(tab: 2)), #"{"closeDevTools":{"tab":2}}"#)
    }

    func testEventsDecodeFromHostJSON() throws {
        let decoder = JSONDecoder()
        func decode(_ text: String) throws -> BrowserHostEvent {
            try decoder.decode(BrowserHostEvent.self, from: Data(text.utf8))
        }
        XCTAssertEqual(try decode(#"{"ready":{"processID":42,"engine":"CEF","acceleratedPaint":true}}"#),
                       .ready(processID: 42, engine: "CEF", acceleratedPaint: true))
        XCTAssertEqual(try decode(#"{"frame":{"tab":1,"frame":{"layer":"popup","surface":77,"pixelWidth":110,"pixelHeight":146,"sequence":9,"paintedAt":123456789012,"source":"accelerated"}}}"#),
                       .frame(tab: 1, frame: BrowserFrame(layer: .popup, surface: 77, pixelWidth: 110, pixelHeight: 146,
                                                          sequence: 9, paintedAt: 123_456_789_012, source: "accelerated")))
        XCTAssertEqual(try decode(#"{"popup":{"tab":1}}"#), .popup(tab: 1, rect: nil))
        XCTAssertEqual(try decode(#"{"cursor":{"tab":1,"cursor":"text"}}"#), .cursor(tab: 1, cursor: .text))
        let menu = try decode(#"{"contextMenu":{"tab":1,"menu":{"id":2,"x":3,"y":4,"items":[{"commandID":110,"title":"Copy","isEnabled":true,"isChecked":false},{"title":"","isEnabled":true,"isChecked":false}]}}}"#)
        XCTAssertEqual(menu, .contextMenu(tab: 1, menu: BrowserContextMenu(id: 2, x: 3, y: 4, items: [
            BrowserContextMenuItem(commandID: 110, title: "Copy", isEnabled: true, isChecked: false),
            BrowserContextMenuItem(commandID: nil, title: "", isEnabled: true, isChecked: false)
        ])))
        XCTAssertEqual(menu.tab, 1)
        XCTAssertEqual(try decode(#"{"contextMenu":{"tab":1,"menu":{"id":2,"x":3,"y":4,"linkURL":"https://a.test/","isImage":false,"isEditable":false,"items":[{"commandID":300,"title":"Spelling","isEnabled":true,"isChecked":false,"children":[{"commandID":301,"title":"Check","isEnabled":true,"isChecked":true}]}]}}}"#),
                       .contextMenu(tab: 1, menu: BrowserContextMenu(id: 2, x: 3, y: 4, items: [
                           BrowserContextMenuItem(commandID: 300, title: "Spelling", isEnabled: true, isChecked: false, children: [
                               BrowserContextMenuItem(commandID: 301, title: "Check", isEnabled: true, isChecked: true)
                           ])
                       ], linkURL: "https://a.test/", isImage: false, isEditable: false)))
        XCTAssertEqual(try decode(#"{"statusText":{"tab":1,"text":"https://a.test/next"}}"#),
                       .statusText(tab: 1, text: "https://a.test/next"))
        XCTAssertEqual(try decode(#"{"statusText":{"tab":1}}"#), .statusText(tab: 1, text: nil))
        XCTAssertEqual(try decode(#"{"zoomLevel":{"tab":1,"percent":110}}"#), .zoomLevel(tab: 1, percent: 110))
        let devTools = try decode(#"{"devToolsWindow":{"tab":4,"isOpen":true}}"#)
        XCTAssertEqual(devTools, .devToolsWindow(tab: 4, isOpen: true))
        XCTAssertEqual(devTools.tab, 4, "a DevTools window's change goes to the tab it inspects")
        XCTAssertNil(try decode(#"{"terminated":{"reason":"signal 9"}}"#).tab)
        XCTAssertEqual(try decode(#"{"newWindow":{"tab":3,"url":"https://a.test/","background":true,"userGesture":true}}"#),
                       .newWindow(tab: 3, url: "https://a.test/", background: true, userGesture: true))
        let popup = try decode(#"{"popupOpened":{"tab":1073741824,"opener":3,"url":"https://b.test/","background":false}}"#)
        XCTAssertEqual(popup, .popupOpened(tab: 1 << 30, opener: 3, url: "https://b.test/", background: false))
        XCTAssertEqual(popup.tab, 1 << 30, "the event belongs to the new window's tab")
        let shown = try decode(#"{"chromiumWindow":{"isShown":true,"titles":["패스키 없음"]}}"#)
        XCTAssertEqual(shown, .chromiumWindow(isShown: true, titles: ["패스키 없음"]))
        XCTAssertEqual(try decode(#"{"chromiumWindow":{"isShown":false}}"#), .chromiumWindow(isShown: false, titles: nil))
        XCTAssertEqual(try decode(#"{"chromiumWindow":{"isShown":true,"titles":["로그인"],"kinds":["signIn"]}}"#),
                       .chromiumWindow(isShown: true, titles: ["로그인"], kinds: ["signIn"]))
        XCTAssertEqual(try decode(#"{"chromiumWindow":{"isShown":true,"titles":["패스키","Print"],"kinds":["passkey","print"],"ids":[41,42],"tabs":[3,-1]}}"#),
                       .chromiumWindow(isShown: true, titles: ["패스키", "Print"], kinds: ["passkey", "print"], ids: [41, 42], tabs: [3, -1]))
        XCTAssertNil(shown.tab, "the event goes to the client, which keeps each window's tab")
    }

    func testFrameReaderSplitsMessagesAcrossChunkBoundaries() throws {
        let first = try BrowserHostFraming.frame(BrowserHostCommand.close(tab: 1))
        let second = try BrowserHostFraming.frame(BrowserHostCommand.shutdown)
        let stream = first + second
        var reader = BrowserHostFrameReader()
        var bodies: [Data] = []
        for index in stream.indices {
            bodies += try reader.append(Data([stream[index]]))
        }
        let decoded = try bodies.map { try JSONDecoder().decode(BrowserHostCommand.self, from: $0) }
        XCTAssertEqual(decoded, [.close(tab: 1), .shutdown])
        XCTAssertEqual(first.prefix(4), Data([0, 0, 0, UInt8(first.count - 4)]))
    }

    func testFrameReaderRejectsAnImpossibleLength() {
        var reader = BrowserHostFrameReader()
        XCTAssertThrowsError(try reader.append(Data([0xFF, 0xFF, 0xFF, 0xFF])))
    }
}

@MainActor
final class BrowserHostClientTests: XCTestCase {
    private final class FakeConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        var terminated = false

        func send(_ command: BrowserHostCommand) {
            sent.append(command)
            if command == .shutdown { eventHandler?(.terminated(reason: "exit status 0")) }
        }

        func terminate() {
            terminated = true
            eventHandler?(.terminated(reason: "signal 15"))
        }
    }

    private var connections: [FakeConnection] = []

    private func makeClient(grace: Duration = .milliseconds(50)) -> BrowserHostClient {
        BrowserHostClient(idleGrace: grace) { [unowned self] in
            let connection = FakeConnection()
            connections.append(connection)
            return connection
        }
    }

    private func viewport() -> BrowserViewport { BrowserViewport(width: 300, height: 200, scale: 2) }

    func testHostStartsColdStaysWarmWithinGraceAndEndsAfterIt() async throws {
        let client = makeClient()
        let first = try client.openTab(url: "about:blank", viewport: viewport())
        XCTAssertEqual(client.launchCount, 1)
        XCTAssertEqual(connections.last?.sent.first, .open(tab: first.id, url: "about:blank", viewport: viewport()))

        first.close()
        XCTAssertTrue(client.isHostRunning, "the host waits out the grace period")
        let warm = try client.openTab(url: "about:blank", viewport: viewport())
        XCTAssertEqual(client.launchCount, 1, "a tab opened within the grace period reuses the host")
        warm.close()

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(client.isHostRunning)
        XCTAssertEqual(connections.last?.sent.last, .shutdown)

        _ = try client.openTab(url: "about:blank", viewport: viewport())
        XCTAssertEqual(client.launchCount, 2, "after the host ended the next tab starts it again")
    }

    func testTerminationReachesOpenTabsAndFailsPendingDevTools() async throws {
        let client = makeClient(grace: .seconds(60))
        let tab = try client.openTab(url: "about:blank", viewport: viewport())
        var received: [BrowserHostEvent] = []
        tab.eventHandler = { received.append($0) }
        let request = Task { try await tab.devTools.send("Runtime.evaluate", ["expression": .string("1")]) }
        try await Task.sleep(for: .milliseconds(20))
        connections.last?.eventHandler?(.terminated(reason: "signal 9"))
        XCTAssertEqual(received, [.terminated(reason: "signal 9")])
        XCTAssertEqual(client.openTabCount, 0)
        XCTAssertFalse(client.isHostRunning)
        do {
            _ = try await request.value
            XCTFail("the request should fail when the host dies")
        } catch let error as BrowserDevToolsError {
            XCTAssertEqual(error, .closed)
        }
    }

    func testDevToolsRepliesRouteByTabAndID() async throws {
        let client = makeClient(grace: .seconds(60))
        let tab = try client.openTab(url: "about:blank", viewport: viewport())
        let request = Task { try await tab.devTools.send("Browser.getVersion") }
        try await Task.sleep(for: .milliseconds(20))
        guard case .devTools(let tabID, let message) = connections.last?.sent.last else {
            return XCTFail("no DevTools command was sent")
        }
        XCTAssertEqual(tabID, tab.id)
        XCTAssertTrue(message.contains(#""method":"Browser.getVersion""#))
        connections.last?.eventHandler?(.devTools(tab: tab.id, message: #"{"id":1,"result":{"product":"Chrome/154"}}"#))
        let result = try await request.value
        XCTAssertEqual(result["product"]?.stringValue, "Chrome/154")
    }

    func testSessionTabIsReusedAndKeptWhileItsPanelIsOpen() async throws {
        let client = makeClient(grace: .milliseconds(150))
        let session = UUID()
        let tab = try client.openTab(forSession: session, url: "https://a.test", viewport: viewport())
        XCTAssertTrue(try client.openTab(forSession: session, url: "https://b.test", viewport: viewport()) === tab)
        XCTAssertEqual(connections.last?.sent.filter { if case .open = $0 { true } else { false } }.count, 1)
        client.attachPanel(to: tab)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(client.tab(forSession: session) === tab, "an open panel keeps its tab")

        client.detachPanel(from: tab)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(client.tab(forSession: session) === tab, "the tab outlives its panel, as the Codex app keeps a thread's page")
        XCTAssertTrue(client.isHostRunning)
        tab.close()
        XCTAssertNil(client.tab(forSession: session))
        XCTAssertTrue(tab.isClosed)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(client.isHostRunning, "the host ends the grace period after the last tab closes")
        XCTAssertTrue(connections.last?.sent.contains(.shutdown) == true)
    }

    func testAnUnwatchedAgentTabStaysUntilItsTaskClosesIt() async throws {
        let client = makeClient(grace: .milliseconds(100))
        let session = UUID()
        let tab = try client.openTab(forSession: session, url: "https://a.test", viewport: .offscreenDefault)
        var activity = 0
        tab.onAgentActivity = { activity += 1 }
        client.noteAgentActivity(forSession: session)
        XCTAssertEqual(activity, 1)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(client.tab(forSession: session) === tab, "no panel and no agent use do not close it")
        XCTAssertTrue(client.isHostRunning)
    }

    func testEventObserversAndThePanelHandlerAllReceiveEvents() throws {
        let client = makeClient(grace: .seconds(60))
        let tab = try client.openTab(forSession: UUID(), url: "https://a.test", viewport: viewport())
        var panel: [BrowserHostEvent] = []
        var agent: [BrowserHostEvent] = []
        tab.eventHandler = { panel.append($0) }
        let token = tab.addEventObserver { agent.append($0) }
        connections.last?.eventHandler?(.address(tab: tab.id, url: "https://a.test/next"))
        tab.removeEventObserver(token)
        connections.last?.eventHandler?(.title(tab: tab.id, title: "Next"))
        XCTAssertEqual(panel.count, 2)
        XCTAssertEqual(agent, [.address(tab: tab.id, url: "https://a.test/next")])
        XCTAssertEqual(tab.currentURL, "https://a.test/next")
    }

    func testDevToolsClientTakesATabsScreenshotsOneAtATime() async throws {
        var sent: [Int64] = []
        var methods: [String] = []
        let devTools = BrowserDevToolsClient { message in
            let value = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8))
            sent.append(value?["id"]?.integerValue ?? 0)
            methods.append(value?["method"]?.stringValue ?? "")
            return true
        }
        let first = Task { try await devTools.send("Page.captureScreenshot") }
        while sent.isEmpty { await Task.yield() }
        let second = Task { try await devTools.send("Page.captureScreenshot") }
        let other = Task { try await devTools.send("Page.getLayoutMetrics") }
        while sent.count < 2 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(methods, ["Page.captureScreenshot", "Page.getLayoutMetrics"])
        devTools.receive(#"{"id":\#(sent[1]),"result":{}}"#)
        _ = try await other.value
        devTools.receive(#"{"id":\#(sent[0]),"error":{"message":"no picture"}}"#)
        let failed = try? await first.value
        XCTAssertNil(failed)
        while sent.count < 3 { await Task.yield() }
        devTools.receive(#"{"id":\#(sent[2]),"result":{"data":"b"}}"#)
        let picture = try await second.value
        XCTAssertEqual(picture["data"]?.stringValue, "b")
    }

    func testDevToolsClientBoundsEventRetentionAndPreservesConsumerSemanticsAcrossTrims() {
        let devTools = BrowserDevToolsClient(maxRetainedEvents: 100) { _ in true }
        let page = BrowserAgentPage(cdp: devTools, tabID: 1)

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"main","loaderId":"doc-1","url":"https://a.test/login"}}}"#)
        devTools.receive(#"{"method":"Page.loadEventFired","params":{}}"#)
        page.seedFrames(.object(["frameTree": .object(["frame": .object(["id": .string("main"), "url": .string("https://a.test/login")])])]),
                        eventMark: devTools.eventCount)
        let fillMark = devTools.eventCount
        page.vaultFills.record(BrowserAgentVaultFill(loaderID: "doc-1", eventMark: fillMark))
        let snapshotMark = devTools.eventCount
        page.replaceRefs(["@e1": .init(node: 1, session: nil)], eventMark: snapshotMark)

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"sub","parentId":"main","url":"file:///tmp/secret.txt"}}}"#)
        for index in 0..<500 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"noise-\#(index)"}]}}"#)
        }
        XCTAssertLessThanOrEqual(devTools.events.count, 100, "retained events stay bounded")
        XCTAssertGreaterThan(devTools.eventBaseOffset, 0)
        XCTAssertEqual(devTools.eventCount, 503)
        XCTAssertTrue(page.vaultFills.holdShownDocument(in: devTools.events, startMark: devTools.eventBaseOffset,
                                                        lastMainNavigation: devTools.lastMainNavigation),
                      "filled document stays protected even after its navigation event was trimmed")
        XCTAssertTrue(page.vaultFills.holdsFirstDocument(of: devTools.events, startMark: devTools.eventBaseOffset,
                                                         lastEvictedMainNavigation: devTools.lastEvictedMainNavigation),
                      "console withholding still knows the active document was filled")
        XCTAssertFalse(page.navigatedSinceSnapshot, "no main-frame navigation happened since snapshot")
        XCTAssertEqual(page.shownFiles(), ["file:///tmp/secret.txt"],
                       "evicted subframe file:// navigation is preserved for shownFiles()")
        XCTAssertEqual(devTools.lastMainNavigation?.loaded, true)

        let beforeNetwork = devTools.eventCount
        for index in 0..<300 {
            devTools.receive(#"{"method":"Network.requestWillBeSent","params":{"requestId":"r\#(index)","type":"Fetch","request":{"method":"GET","url":"https://a.test/\#(index)"}}}"#)
        }
        XCTAssertEqual(devTools.eventCount, beforeNetwork, "network events go to the network log, not the shared event log")
        XCTAssertEqual(devTools.networkLog?.requests(sinceNavigation: false).count, BrowserNetworkLog.capacity)

        devTools.receive(#"{"method":"Page.frameStartedNavigating","params":{"frameId":"main","url":"https://a.test/dashboard"}}"#)
        let pendingStartMark = devTools.eventCount - 1
        for index in 0..<200 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"pending-\#(index)"}]}}"#)
        }
        let pending = devTools.pendingNavigation()
        XCTAssertEqual(pending?.index, pendingStartMark, "pending navigation mark stays monotonic across trims")
        XCTAssertEqual(pending?.url, "https://a.test/dashboard")

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"main","loaderId":"doc-2","url":"https://a.test/dashboard"}}}"#)
        XCTAssertNil(devTools.pendingNavigation())
        for index in 0..<500 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"after-\#(index)"}]}}"#)
        }
        XCTAssertTrue(page.navigatedSinceSnapshot, "main-frame navigation since snapshot survives eviction")
        XCTAssertEqual(page.mainFrameNavigation(since: snapshotMark), "https://a.test/dashboard")
        XCTAssertFalse(page.vaultFills.holdShownDocument(in: devTools.events, startMark: devTools.eventBaseOffset,
                                                         lastMainNavigation: devTools.lastMainNavigation),
                       "moving to an unfilled document lifts the vault hold even after eviction")
        XCTAssertFalse(page.vaultFills.holdsFirstDocument(of: devTools.events, startMark: devTools.eventBaseOffset,
                                                          lastEvictedMainNavigation: devTools.lastEvictedMainNavigation),
                       "console withholding lifts for an unfilled document after eviction")
        XCTAssertEqual(page.shownFiles(), [], "main-frame navigation clears prior subframe file:// entries")

        let recentMark = devTools.eventCount
        devTools.receive(#"{"method":"WebAuthn.credentialAsserted","params":{"authenticatorId":"a1"}}"#)
        let recent = devTools.events(since: recentMark)
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent.first?.method, "WebAuthn.credentialAsserted")

        devTools.browserReleased()
        XCTAssertTrue(devTools.events.isEmpty)
        XCTAssertEqual(devTools.eventBaseOffset, 0)
        XCTAssertEqual(devTools.eventCount, 0)
        XCTAssertNil(devTools.lastMainNavigation)
        XCTAssertNil(devTools.pendingNavigation())
    }

    func testDevToolsClientCapsHeavyEventStreamAndReleasesOffMainActor() {
        var client: BrowserDevToolsClient? = BrowserDevToolsClient { _ in true }
        let payload = #"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"object","preview":{"properties":[{"name":"a","value":"1"},{"name":"b","value":"2"},{"name":"c","value":"3"},{"name":"d","value":"4"}]}}]}}"#
        for _ in 0..<20_000 {
            client?.receive(payload)
        }
        XCTAssertLessThanOrEqual(client?.events.count ?? Int.max, BrowserDevToolsClient.defaultMaxRetainedEvents)
        XCTAssertGreaterThan(client?.eventBaseOffset ?? 0, 0)
        XCTAssertEqual(client?.eventCount, 20_000)

        client?.close()
        XCTAssertEqual(client?.events.count, 0)
        XCTAssertEqual(client?.eventBaseOffset, 0)
        XCTAssertEqual(client?.eventCount, 0)

        for _ in 0..<2_000 {
            client?.receive(payload)
        }
        XCTAssertLessThanOrEqual(client?.events.count ?? Int.max, BrowserDevToolsClient.defaultMaxRetainedEvents)
        client = nil
    }

    func testDevToolsClientNeverDropsEvictedFileFramesAndFlagsOverflowForReseed() {
        let devTools = BrowserDevToolsClient(maxRetainedEvents: 100) { _ in true }
        let page = BrowserAgentPage(cdp: devTools, tabID: 1)

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"main","loaderId":"doc-1","url":"file:///workspace/index.html"}}}"#)
        page.seedFrames(.object(["frameTree": .object(["frame": .object(["id": .string("main"), "url": .string("file:///workspace/index.html")])])]),
                        eventMark: devTools.eventCount)

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"f0","parentId":"main","url":"file:///outside/secret.txt"}}}"#)
        for index in 0..<300 {
            devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"web-\#(index)","parentId":"main","url":"https://example.test/\#(index)"}}}"#)
            devTools.receive(#"{"method":"Page.frameDetached","params":{"frameId":"web-\#(index)"}}"#)
        }
        for index in 0..<200 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"n-\#(index)"}]}}"#)
        }
        XCTAssertNil(devTools.evictedFileFramesOverflowMark, "non-file tombstones must not trigger file overflow")
        XCTAssertFalse(page.needsFrameTreeRefreshForShownFiles)
        XCTAssertTrue(page.shownFiles().contains("file:///outside/secret.txt"),
                      "non-file frame churn must never drop an evicted file: frame")

        let beforeFloodMark = devTools.eventCount
        page.seedFrames(.object(["frameTree": .object(["frame": .object(["id": .string("main"), "url": .string("file:///workspace/index.html")])])]),
                        eventMark: beforeFloodMark)
        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"f0","parentId":"main","url":"file:///outside/secret.txt"}}}"#)
        for index in 1...(BrowserDevToolsClient.maxEvictedFileFrameUpdates + 10) {
            devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"f\#(index)","parentId":"main","url":"file:///workspace/child-\#(index).html"}}}"#)
        }
        for index in 0..<200 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"overflow-\#(index)"}]}}"#)
        }
        XCTAssertEqual(devTools.evictedFrameUpdates["f0"]?.fileURL, "file:///outside/secret.txt",
                       "existing active file: entries are never arbitrarily pruned")
        XCTAssertNotNil(devTools.evictedFileFramesOverflowMark)
        XCTAssertTrue(page.needsFrameTreeRefreshForShownFiles,
                      "exceeding the evicted file: frame cap must force a Page.getFrameTree re-seed")

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"main","loaderId":"doc-2","url":"https://example.test/"}}}"#)
        for index in 0..<200 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"post-nav-\#(index)"}]}}"#)
        }
        XCTAssertNil(devTools.evictedFileFramesOverflowMark)
        XCTAssertFalse(page.needsFrameTreeRefreshForShownFiles)
        XCTAssertEqual(page.shownFiles(), [])
    }

    func testDevToolsClientEvictedMainNavWithoutFrameIDAndPendingNavBeforeMainFrameKnown() {
        let devTools = BrowserDevToolsClient(maxRetainedEvents: 20) { _ in true }

        devTools.receive(#"{"method":"Page.frameStartedNavigating","params":{"frameId":"sub-1","url":"https://ads.test/frame"}}"#)
        devTools.receive(#"{"method":"Page.frameStartedNavigating","params":{"frameId":"main-1","url":"https://app.test/next"}}"#)
        let mainStartMark = devTools.eventCount - 1
        for index in 0..<40 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"p-\#(index)"}]}}"#)
        }
        devTools.mainFrameID = "main-1"
        let pending = devTools.pendingNavigation()
        XCTAssertEqual(pending?.index, mainStartMark)
        XCTAssertEqual(pending?.url, "https://app.test/next")

        devTools.receive(#"{"method":"Page.frameNavigated","params":{"frame":{"loaderId":"doc-no-id","url":"https://app.test/landed"}}}"#)
        XCTAssertNil(devTools.pendingNavigation())
        XCTAssertEqual(devTools.lastMainNavigation?.loaderID, "doc-no-id")
        XCTAssertEqual(devTools.lastMainNavigation?.url, "https://app.test/landed")
        for index in 0..<40 {
            devTools.receive(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"evict-\#(index)"}]}}"#)
        }
        XCTAssertEqual(devTools.lastEvictedMainNavigation?.loaderID, "doc-no-id")
        XCTAssertEqual(devTools.lastEvictedMainNavigation?.url, "https://app.test/landed")
    }

    @MainActor
    func testTheContextMenuOffersChromesItemsForWhatItIsOn() {
        let page = [
            BrowserContextMenuItem(commandID: 100, title: "Back", isEnabled: true, isChecked: false),
            BrowserContextMenuItem(commandID: 101, title: "Forward", isEnabled: false, isChecked: false),
            BrowserContextMenuItem(commandID: nil, title: "", isEnabled: true, isChecked: false),
            BrowserContextMenuItem(commandID: 131, title: "Print…", isEnabled: true, isChecked: false),
            BrowserContextMenuItem(commandID: 132, title: "View Source", isEnabled: true, isChecked: false)
        ]
        let onPage = BrowserContextMenu(id: 1, x: 0, y: 0, items: page)
        XCTAssertEqual(BrowserContextMenuEntry.entries(for: onPage),
                       [.page(page[0]), .page(page[1]), .reload, .separator, .page(page[3])])
        XCTAssertEqual(BrowserPageMenuAction.actions(for: onPage, pageURL: "https://a.test/"), [])

        let onLinkedImage = BrowserContextMenu(id: 1, x: 0, y: 0, items: page, linkURL: "https://a.test/next",
                                               sourceURL: "https://a.test/i.png", isImage: true)
        XCTAssertEqual(BrowserContextMenuEntry.entries(for: onLinkedImage), [], "no page navigation on a link or an image")
        XCTAssertEqual(BrowserPageMenuAction.actions(for: onLinkedImage, pageURL: "https://a.test/"), [
            .openLinkInNewTab("https://a.test/next"), .copyLinkAddress("https://a.test/next"),
            .openImageInNewTab("https://a.test/i.png"), .saveImage("https://a.test/i.png"), .copyImage("https://a.test/i.png")
        ])
        XCTAssertEqual(BrowserPageMenuAction.actions(for: BrowserContextMenu(id: 1, x: 0, y: 0, items: [],
                                                                           sourceURL: "https://a.test/v.mp4", isImage: false), pageURL: "https://a.test/"), [])

        let copy = BrowserContextMenuItem(commandID: 113, title: "Copy", isEnabled: true, isChecked: false)
        let selected = BrowserContextMenu(id: 1, x: 0, y: 0, items: [copy],
                                          selectionText: "  a long selection\nthat goes on past what the menu names  ")
        XCTAssertEqual(BrowserContextMenuEntry.entries(for: selected), [.page(copy)])
        let search = BrowserPageMenuAction.actions(for: selected, pageURL: "https://a.test/")
        XCTAssertEqual(search, [.searchWeb("a long selection\nthat goes on past what the menu names")])
        XCTAssertEqual(BrowserPageMenuAction.shortened("a long selection\nthat goes on past what the menu names"),
                       "a long selection that goes on pa…", "on one line, cut as Chrome names it")
    }
}
