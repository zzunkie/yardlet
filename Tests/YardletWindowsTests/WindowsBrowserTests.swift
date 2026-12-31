import Foundation
import WebView2Core
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsBrowserTests: XCTestCase {
    func testTheWebViewLibraryIsFoundWithoutARegistration() throws {
        let version = try CoreWebView2Environment.compareBrowserVersionString("120.0.0.0", "119.0.0.0")
        XCTAssertEqual(version, 1)
    }

    func testARuntimeOlderThanTheBindingsIsNotUsed() throws {
        XCTAssertTrue(WebPageRules.isRecentEnough(runtime: "159.0.4402.72"))
        XCTAssertTrue(WebPageRules.isRecentEnough(runtime: "160.0.4500.1 beta"))
        XCTAssertFalse(WebPageRules.isRecentEnough(runtime: "120.0.2210.91"))
        for unknown in ["", "159", "a.b.c.d"] { XCTAssertFalse(WebPageRules.isRecentEnough(runtime: unknown), unknown) }

        let list = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Windows/Bindings/projections.json")
        let text = try String(contentsOf: list, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\": \"1.0.\(WebPageRules.oldestRuntimeBuild)."), "the WebView2 package's build")
    }

    func testARuntimeInstalledLaterIsFoundWithoutARestart() {
        final class Installed: @unchecked Sendable {
            var version: String?
            var looks = 0
        }
        let installed = Installed()
        let runtime = InstalledRuntime {
            installed.looks += 1
            return installed.version
        }
        XCTAssertNil(runtime.version)
        installed.version = "120.0.2210.91"
        XCTAssertNil(runtime.version)
        installed.version = "159.0.4402.72"
        XCTAssertEqual(runtime.version, "159.0.4402.72")
        XCTAssertEqual(runtime.version, "159.0.4402.72")
        XCTAssertEqual(installed.looks, 3)
    }

    func testAddressesGoToThePageAnAppOrNowhere() {
        for address in ["https://example.com", "http://localhost:3000/a", "file:///C:/a.html", "about:blank", "data:text/html,a", ""] {
            XCTAssertEqual(WebPageRules.destination(of: address), .page, address)
        }
        for address in ["mailto:a@b.c", "zoommtg://join", "tel:123", "vscode://file/a"] {
            XCTAssertEqual(WebPageRules.destination(of: address), .app, address)
        }
        for address in ["edge://version", "chrome://version", "view-source:https://a", "javascript:alert(1)", "c:/a", "nothing"] {
            XCTAssertEqual(WebPageRules.destination(of: address), .refused, address)
        }
    }

    func testAFileOfAnotherComputerIsKnownByItsShare() {
        XCTAssertEqual(WebPageRules.share(of: "file://Server/Docs/a.html"), "server/docs")
        XCTAssertEqual(WebPageRules.share(of: "FILE:////server/docs/b/c.png"), "server/docs")
        XCTAssertNotEqual(WebPageRules.share(of: "file://server/other/a.html"), "server/docs")
        for address in ["file:///C:/a.html", "file://localhost/C:/a.html", "https://server/docs/a.html", "about:blank"] {
            XCTAssertNil(WebPageRules.share(of: address), address)
        }
        XCTAssertEqual(WebPageRules.navigatedAddress("Page.navigate", params: #"{"url":"file://server/docs/a.html"}"#),
                       "file://server/docs/a.html")
        XCTAssertNil(WebPageRules.navigatedAddress("Runtime.evaluate", params: #"{"url":"file://server/docs/a.html"}"#))
    }

    func testAnAgentsKeysThatPasteAreKnown() throws {
        for name in ["Control+v", "Control+Shift+v", "Shift+Insert"] {
            XCTAssertTrue(try XCTUnwrap(BrowserAgentKeyPress.parse(name)).pastes(usesMacEditingCommands: false), name)
        }
        for name in ["v", "Control+c", "Insert"] {
            XCTAssertFalse(try XCTUnwrap(BrowserAgentKeyPress.parse(name)).pastes(usesMacEditingCommands: false), name)
        }
        XCTAssertTrue(WindowsClipboard.refusesHistory(Data([0, 0, 0, 0])))
        XCTAssertFalse(WindowsClipboard.refusesHistory(Data([1, 0, 0, 0])))
        XCTAssertFalse(WindowsClipboard.refusesHistory(nil))
    }

    func testProfileNamesAreOnesWebViewTakes() {
        let id = UUID().uuidString
        let names = [nil, BrowserTabProfile(key: id, kind: .named), BrowserTabProfile(key: id, kind: .ephemeral), BrowserTabProfile(key: id)]
            .map { WebPageRules.profileName(of: $0) }
        XCTAssertEqual(names, ["Default", "Profile-\(id)", "Temporary-\(id)", "Task-\(id)"])
        for name in names {
            XCTAssertLessThanOrEqual(name.count, 64)
            XCTAssertTrue(name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }, name)
        }
    }

    func testAPageInUseIsNotLetGo() {
        XCTAssertNil(WebPageSignals().refusal(urgent: false))
        XCTAssertEqual(WebPageSignals(isLoading: true, isPosted: true).refusal(urgent: true), "loading")
        XCTAssertEqual(WebPageSignals(isCapturing: true).refusal(urgent: true), "capturing")
        XCTAssertEqual(WebPageSignals(hasPlayedSound: true).refusal(urgent: true), "audible")
        XCTAssertNil(WebPageSignals(hasPlayedSound: true, isMuted: true).refusal(urgent: false))
        XCTAssertEqual(WebPageSignals(isPosted: true).refusal(urgent: true), "post")
        XCTAssertEqual(WebPageSignals(mayNotify: true).refusal(urgent: false), "notifications")
        XCTAssertNil(WebPageSignals(mayNotify: true).refusal(urgent: true))
    }

    func testEveryFrameIsAskedBeforeAPageIsLetGo() {
        func refusal(_ page: String, _ frames: [String] = [], isMuted: Bool = false, allowsForm: Bool = false) -> String? {
            WebPageAnswer.refusal(WebPageAnswer(page), frames: frames.map(WebPageAnswer.init), isMuted: isMuted, allowsForm: allowsForm)
        }
        XCTAssertNil(refusal("0"))
        XCTAssertNil(refusal("0", ["8", "null"]), "the page read its own frames")
        XCTAssertNil(refusal("32", ["16", "0", "0", "8"]))
        XCTAssertEqual(refusal("32", ["0", "8"]), "unread")
        XCTAssertEqual(refusal("16", ["null"]), "unread")
        XCTAssertEqual(refusal("null", ["0"]), "unread")
        XCTAssertEqual(refusal("16", ["2"]), "form")
        XCTAssertEqual(refusal("2"), "form")
        XCTAssertNil(refusal("16", ["2"], allowsForm: true))
        XCTAssertEqual(refusal("16", ["1"], allowsForm: true), "media")
        XCTAssertNil(refusal("1", isMuted: true))
        XCTAssertEqual(refusal("20", isMuted: true, allowsForm: true), "pdf")
    }

    func testLoadErrorsHaveChromiumsCodes() {
        XCTAssertEqual(WebPageRules.loadError(.operationCanceled, httpStatus: 0).code, -3)
        XCTAssertEqual(WebPageRules.loadError(.hostNameNotResolved, httpStatus: 0).code, -105)
        XCTAssertEqual(WebPageRules.loadError(.unknown, httpStatus: 404).code, -379)
        XCTAssertEqual(WebPageRules.loadError(.unknown, httpStatus: 0).code, -2)
    }

    func testAServersSignInNamesItsSite() {
        XCTAssertEqual(WebPageRules.signInRealm(#"Basic realm="Staff only", charset="UTF-8""#), "Staff only")
        XCTAssertEqual(WebPageRules.signInRealm(#"Digest nonce="a1", Realm="Files""#), "Files")
        XCTAssertEqual(WebPageRules.signInRealm("NTLM"), "")
        XCTAssertEqual(WebPageRules.signInSite("https://example.com/a?b"), "example.com")
        XCTAssertEqual(WebPageRules.signInSite("https://name@example.com:8443/a"), "example.com:8443")
        XCTAssertEqual(WebPageRules.signInSite("http://127.0.0.1:8080/a"), "http://127.0.0.1:8080")
    }

    @MainActor
    func testASignInAskedAgainAtTheSamePlaceWasRefused() {
        let page = "https://example.com/files", place = "https://example.com Files"
        let answer = WebPageSignInAnswer(place: place, addresses: [page], name: "dana")
        XCTAssertEqual(answer.refusedName(at: page, in: place), "dana")
        XCTAssertNil(answer.refusedName(at: "https://example.com/other", in: place))
        XCTAssertNil(answer.refusedName(at: page, in: "https://example.com Staff"))
        XCTAssertTrue(answer.mayBeRefused(at: "https://example.com/files"))
        XCTAssertFalse(answer.mayBeRefused(at: "https://example.org/files"))
        XCTAssertFalse(answer.mayBeRefused(at: "about:blank"))
    }

    func testCameraAndMicrophoneAreOneQuestionWhenAskedTogether() {
        XCTAssertTrue(WebPageRules.asksTogether(["camera"], "microphone", after: .milliseconds(20)))
        XCTAssertTrue(WebPageRules.asksTogether(["microphone"], "camera", after: .milliseconds(20)))
        XCTAssertFalse(WebPageRules.asksTogether(["camera"], "microphone", after: .seconds(2)))
        XCTAssertFalse(WebPageRules.asksTogether(["camera"], "camera", after: .milliseconds(20)))
        XCTAssertFalse(WebPageRules.asksTogether(["camera"], "geolocation", after: .milliseconds(20)))
        XCTAssertFalse(WebPageRules.asksTogether(["geolocation"], "camera", after: .milliseconds(20)))
    }

    func testAPageWithABadCertificateSaysWhy() {
        for status in [CoreWebView2WebErrorStatus.certificateCommonNameIsIncorrect, .certificateExpired, .certificateRevoked,
                       .certificateIsInvalid] {
            XCTAssertTrue(WebPageRules.isCertificateError(status))
        }
        XCTAssertFalse(WebPageRules.isCertificateError(.operationCanceled))
        XCTAssertFalse(WebPageRules.isCertificateError(.hostNameNotResolved))

        let address = "https://127.0.0.1:8443/"
        XCTAssertEqual(WebPageRules.errorText("ERR_CERT_DATE_INVALID", code: -201, url: address),
                       L10n.string("The server's certificate has expired, or the date and time of this PC are wrong.")
                           + "\nERR_CERT_DATE_INVALID (-201)\n\(address)")
        XCTAssertEqual(WebPageRules.errorText("ERR_CERT_INVALID", code: -207, url: address),
                       L10n.string("A secure connection to the server couldn't be made.") + "\nERR_CERT_INVALID (-207)\n\(address)")
        XCTAssertEqual(WebPageRules.errorText("ERR_FAILED", code: -2, url: address),
                       L10n.string("Check the address and whether its server is running.") + "\nERR_FAILED (-2)\n\(address)")
    }

    func testAPageThatCannotLoadSaysWhyAboveTheCode() {
        func words(_ status: CoreWebView2WebErrorStatus, httpStatus: Int = 0) -> [String] {
            let error = WebPageRules.loadError(status, httpStatus: httpStatus)
            return WebPageRules.errorText(error.name, code: error.code, url: "https://a.test/").components(separatedBy: "\n")
        }
        let reasons: [(CoreWebView2WebErrorStatus, String, String)] = [
            (.disconnected, "This PC isn't connected to the internet.", "ERR_INTERNET_DISCONNECTED (-106)"),
            (.hostNameNotResolved, "The server couldn't be found. Check the address and your internet connection.",
             "ERR_NAME_NOT_RESOLVED (-105)"),
            (.cannotConnect, "Couldn't connect to the server.", "ERR_CONNECTION_FAILED (-104)"),
            (.connectionReset, "The connection to the server was lost.", "ERR_CONNECTION_RESET (-101)"),
            (.timeout, "The server took too long to answer.", "ERR_TIMED_OUT (-118)"),
            (.redirectFailed, "This page sends the browser from one address to the next without end.", "ERR_TOO_MANY_REDIRECTS (-310)"),
        ]
        for (status, reason, code) in reasons {
            XCTAssertEqual(words(status), [L10n.string(reason), code, "https://a.test/"])
        }
        XCTAssertEqual(words(.unknown, httpStatus: 502).first, L10n.string("The server answered with an error and sent no page."))
    }

    func testTheHeadSaysHowThePageIsDoing() {
        func words(unresponsive: Bool = false, crashed: Bool = false, error: Bool = false, loading: Bool = false,
                   tab: Bool = true) -> String? {
            BrowserPanelText.state(isUnresponsive: unresponsive, isCrashed: crashed, hasError: error, isLoading: loading, hasTab: tab)
        }
        XCTAssertEqual(words(unresponsive: true, crashed: true, error: true, loading: true), L10n.string("Not responding"))
        XCTAssertEqual(words(crashed: true, error: true, loading: true), L10n.string("Crashed"))
        XCTAssertEqual(words(error: true, loading: true), L10n.string("Unavailable"))
        XCTAssertEqual(words(loading: true), L10n.string("Loading"))
        XCTAssertEqual(words(), L10n.string("Ready"))
        XCTAssertNil(words(tab: false))
    }

    func testOnlyAProcessThatShowsThePageEndsIt() {
        for kind in [CoreWebView2ProcessFailedKind.browserProcessExited, .renderProcessExited, .frameRenderProcessExited] {
            XCTAssertTrue(WebPageRules.endsPage(kind))
        }
        for kind in [CoreWebView2ProcessFailedKind.gpuProcessExited, .utilityProcessExited, .renderProcessUnresponsive] {
            XCTAssertFalse(WebPageRules.endsPage(kind))
        }
        XCTAssertFalse(WebPageRules.endsPage(nil))
    }

    func testScreenshotsOfATabAreTakenOneAtATime() async throws {
        var sent: [String] = []
        let client = BrowserDevToolsClient { sent.append($0); return true }
        let shots = (1...3).map { _ in Task { try await client.send("Page.captureScreenshot", timeout: .seconds(20)) } }
        while sent.isEmpty { await Task.yield() }
        let other = Task { try await client.send("Page.getLayoutMetrics") }
        while sent.count < 2 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        let requests = try sent.map { try XCTUnwrap(WebPageRules.devToolsRequest($0)) }
        XCTAssertEqual(requests.map(\.method), ["Page.captureScreenshot", "Page.getLayoutMetrics"])

        client.receive(WebPageRules.devToolsFailure(requests[0].id, message: "no picture"))
        while sent.count < 3 { await Task.yield() }
        client.receive(WebPageRules.devToolsAnswer(requests[1].id, result: "{}"))
        client.receive(WebPageRules.devToolsAnswer(try XCTUnwrap(WebPageRules.devToolsRequest(sent[2])).id, result: "{\"data\":\"b\"}"))
        while sent.count < 4 { await Task.yield() }
        client.receive(WebPageRules.devToolsAnswer(try XCTUnwrap(WebPageRules.devToolsRequest(sent[3])).id, result: "{\"data\":\"c\"}"))
        _ = try await other.value
        var pictures: [String?] = []
        for shot in shots { pictures.append(try? await shot.value["data"]?.stringValue) }
        XCTAssertEqual(pictures.compactMap { $0 }.sorted(), ["b", "c"])
        XCTAssertEqual(sent.count, 4)
    }

    func testDevToolsMessagesAreTheProtocolsOwn() async throws {
        var sent: [String] = []
        let client = BrowserDevToolsClient { sent.append($0); return true }
        let answer = Task { try await client.send("Runtime.evaluate", ["expression": .string("\"a\"")], session: "S") }
        while sent.isEmpty { await Task.yield() }
        let request = try XCTUnwrap(WebPageRules.devToolsRequest(sent[0]))
        XCTAssertEqual(request.method, "Runtime.evaluate")
        XCTAssertEqual(request.session, "S")
        XCTAssertTrue(request.params.contains("expression"))
        client.receive(WebPageRules.devToolsAnswer(request.id, result: "{\"value\":7}"))
        let value = try await answer.value
        XCTAssertEqual(value["value"]?.integerValue, 7)

        let failing = Task { try await client.send("DOM.describeNode") }
        while sent.count < 2 { await Task.yield() }
        let second = try XCTUnwrap(WebPageRules.devToolsRequest(sent[1]))
        XCTAssertNil(second.session)
        client.receive(WebPageRules.devToolsFailure(second.id, message: "no \"node\""))
        do {
            _ = try await failing.value
            XCTFail("It must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no \\\"node\\\""), error.localizedDescription)
        }
        client.receive(WebPageRules.devToolsEvent("Page.loadEventFired", params: "{\"timestamp\":1}", session: ""))
        client.receive(WebPageRules.devToolsEvent("Page.loadEventFired", params: "", session: "S"))
        XCTAssertEqual(client.events.map(\.method), ["Page.loadEventFired"])
    }

    func testZoomGoesByTheBrowsersSteps() {
        XCTAssertEqual(WebPageZoom.after(.zoomIn, at: 100), 110)
        XCTAssertEqual(WebPageZoom.after(.zoomOut, at: 100), 90)
        XCTAssertEqual(WebPageZoom.after(.zoomIn, at: 500), 500)
        XCTAssertEqual(WebPageZoom.after(.zoomOut, at: 25), 25)
        XCTAssertEqual(WebPageZoom.after(.reset, at: 175), 100)
        XCTAssertEqual(WebPageZoom.metrics(width: 1000, height: 700, percent: 125),
                       "{\"width\":800,\"height\":560,\"deviceScaleFactor\":0,\"mobile\":false,\"scale\":1.25}")
        XCTAssertEqual(WebPageZoom.site(of: "https://Example.com/a"), "example.com")
        XCTAssertEqual(WebPageZoom.site(of: "file:///C:/a.html"), "file")
    }

    func testAPageOfAChosenSizeFitsThePanel() {
        let free = WebPageStage(emulation: nil, width: 500, height: 700, interfaceScale: 1)
        XCTAssertNil(free.size)
        XCTAssertEqual([free.left, free.right, free.bottom, free.scale], [0, 0, 0, 1])
        let phone = WebPageStage(emulation: BrowserViewportEmulation(BrowserViewportEmulation.mobile, owner: .person),
                                 width: 500, height: 900, interfaceScale: 1)
        XCTAssertEqual(phone.size?.width, 375)
        XCTAssertEqual([phone.left, phone.right, phone.bottom, phone.scale], [63, 62, 88, 1])
        let laptop = WebPageStage(emulation: BrowserViewportEmulation(BrowserViewportEmulation.laptop, owner: .agent),
                                  width: 512, height: 700, interfaceScale: 1.25)
        XCTAssertEqual([laptop.left, laptop.right, laptop.bottom], [0, 512 - 1280, 700 - 800])
        XCTAssertEqual(laptop.scale, 0.4, accuracy: 0.001)
        XCTAssertEqual(laptop.point(x: 100, y: 50, zoomPercent: 200).x, 40, accuracy: 0.001)
        XCTAssertEqual(free.point(x: 100, y: 50, zoomPercent: 200).y, 100)
    }

    func testAPageKeepsItsPlaceWhenWindowsEnlargesText() {
        let phone = WebPageStage(emulation: BrowserViewportEmulation(BrowserViewportEmulation.mobile, owner: .person),
                                 width: 500, height: 900, interfaceScale: 1, textScale: 1.5)
        XCTAssertEqual(phone.size?.width, 562.5)
        XCTAssertEqual([phone.left, phone.right], [63, 500 - 63 - 562.5])
        XCTAssertEqual(phone.scale, 1 / 1.5, accuracy: 0.001)
        XCTAssertEqual(phone.point(x: 100, y: 50, zoomPercent: 100).x, 163, accuracy: 0.001)
        let free = WebPageStage(emulation: nil, width: 500, height: 700, interfaceScale: 1, textScale: 1.5)
        XCTAssertEqual([free.right, free.scale], [0, 1])
        XCTAssertEqual(free.point(x: 100, y: 50, zoomPercent: 200).y, 150)
    }

    func testABrowserWindowOpensOverItsTask() {
        let area = DesktopWindowPlacement.Frame(x: 0, y: 0, width: 1920, height: 1040)
        let task = DesktopWindowPlacement.Frame(x: 100, y: 100, width: 1400, height: 900)
        XCTAssertEqual(DesktopWindowPlacement.over(task, width: 1100, height: 780, offset: 40, in: area),
                       DesktopWindowPlacement.Frame(x: 290, y: 200, width: 1100, height: 780))
        XCTAssertEqual(DesktopWindowPlacement.over(nil, width: 2200, height: 780, offset: 40, in: area),
                       DesktopWindowPlacement.Frame(x: 0, y: 170, width: 1920, height: 780))
    }

    func testTheViewportMenuNamesTheChosenSize() {
        XCTAssertEqual(BrowserViewportChoice.all(for: nil).map(\.id),
                       ["responsive", "1280x800", "1024x768", "mobile", "tablet"])
        XCTAssertEqual(BrowserViewportChoice.current(in: nil), BrowserViewportChoice.responsive)
        let own = BrowserViewportEmulation(width: 600, height: 400, owner: .person)
        XCTAssertEqual(BrowserViewportChoice.current(in: own), BrowserViewportChoice.custom)
        XCTAssertEqual(BrowserViewportChoice.all(for: own).last?.title, L10n.format("Custom (%@)", "600 × 400"))
        let agents = BrowserViewportEmulation(BrowserViewportEmulation.tablet, owner: .agent)
        XCTAssertEqual(BrowserViewportChoice.all(for: agents).last?.title,
                       L10n.format("%@ · Set by the agent", L10n.format("Tablet (%@)", "768 × 1024")))
    }

    func testWhatASiteMayDoIsKeptByProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "SiteChoices.json")
        let named = BrowserTabProfile(key: "A", kind: .named), temporary = BrowserTabProfile(key: "B", kind: .ephemeral)
        let choices = WebPageSiteChoices(file: file)
        choices.setPopups(allowed: true, from: "https://example.com/page?a=1", profile: nil)
        choices.setPopups(allowed: true, from: "https://example.com", profile: temporary)
        choices.allowApp(scheme: "zoommtg", from: "https://example.com:443", profile: named)
        choices.setPopups(allowed: true, from: "file:///C:/a.html", profile: nil)
        StateFileWriter.shared.flush()
        let read = WebPageSiteChoices(file: file)
        XCTAssertTrue(read.allowsPopups(from: "https://EXAMPLE.com/other", profile: nil))
        XCTAssertFalse(read.allowsPopups(from: "http://example.com", profile: nil))
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: named))
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: temporary))
        XCTAssertFalse(read.allowsPopups(from: "file:///C:/a.html", profile: nil))
        XCTAssertTrue(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: named))
        XCTAssertFalse(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: nil))
        read.setPopups(allowed: false, from: "https://example.com", profile: nil)
        read.forget(profile: "Profile-A")
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: nil))
        XCTAssertFalse(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: named))
    }

    func testKeysInAPageAreTheBrowsers() {
        func press(_ letter: Character, shift: Bool = false, alt: Bool = false) -> TerminalKeys.Press {
            TerminalKeys.Press(key: Int32(letter.asciiValue ?? 0), control: true, shift: shift, alt: alt)
        }
        XCTAssertEqual(BrowserPanelCommand.of(press("L"), inPage: true), .focusAddress)
        XCTAssertEqual(BrowserPanelCommand.of(press("R", shift: true), inPage: true), .reloadIgnoringCache)
        XCTAssertEqual(BrowserPanelCommand.of(press("T", shift: true), inPage: true), .reopenClosedTab)
        XCTAssertEqual(BrowserPanelCommand.of(press("4"), inPage: true), .selectTab(4))
        XCTAssertEqual(BrowserPanelCommand.of(TerminalKeys.Press(key: 0x25, alt: true), inPage: true), .back)
        for own in [press("C"), press("V"), press("A"), press("Z"), press("J"), press("K"), press("B"), press("L", alt: true)] {
            XCTAssertNil(BrowserPanelCommand.of(own, inPage: true), "\(own)")
        }
        XCTAssertTrue(BrowserPanelCommand.staysInPage(press("B")))
        XCTAssertFalse(BrowserPanelCommand.staysInPage(press("K")))
        let chosen = WindowsShortcutTable.standard.assigning(.letter("B"), to: .palette, send: .return, replacing: [.toggleSidebar])
        XCTAssertFalse(BrowserPanelCommand.staysInPage(press("B"), table: chosen))
        let other = WindowsShortcutTable.standard.assigning(.letter("Q"), to: .palette, send: .return)
        XCTAssertTrue(BrowserPanelCommand.staysInPage(press("B"), table: other))
    }

    func testKeysBesideThePageLeaveTheWindowItsOwn() {
        func press(_ key: Int32, control: Bool = true) -> TerminalKeys.Press { TerminalKeys.Press(key: key, control: control) }
        XCTAssertEqual(BrowserPanelCommand.of(press(0x54), inPage: false), .newTab)
        XCTAssertEqual(BrowserPanelCommand.of(press(0x74, control: false), inPage: false), .reload)
        XCTAssertNil(BrowserPanelCommand.of(press(0x34), inPage: false))
        XCTAssertNil(BrowserPanelCommand.of(press(0x09), inPage: false))
        XCTAssertNil(BrowserPanelCommand.of(press(0x30), inPage: false))
    }

    func testCtrlWheelZoomsByWhatNoPageCancelled() {
        var turns = WebPageWheelTurns()
        XCTAssertFalse(turns.isWaiting)
        turns.turned(by: 120)
        XCTAssertEqual(turns.heard([WebPageWheelAnswer("null"), nil]), [])
        XCTAssertTrue(turns.isWaiting, "the page hasn't got the wheel yet")
        XCTAssertEqual(turns.heard([WebPageWheelAnswer("[120,120]"), nil]), [.zoomIn])
        XCTAssertFalse(turns.isWaiting)
        turns.turned(by: -240)
        XCTAssertEqual(turns.heard([WebPageWheelAnswer("[-240,-120]")]), [.zoomOut])
        turns.turned(by: 120)
        XCTAssertEqual(turns.heard([nil, WebPageWheelAnswer("[120,0]")]), [], "a map in a frame took it")
        XCTAssertFalse(turns.isWaiting)
        for expected in [[], [], [BrowserZoomAction.zoomIn]] {
            turns.turned(by: 40)
            XCTAssertEqual(turns.heard([WebPageWheelAnswer("[40,40]")]), expected, "a touchpad's small turns add up")
        }
    }

    func testAPageThatHearsNoWheelIsZoomedUnlessItIsAPDF() {
        var turns = WebPageWheelTurns()
        for (answer, expected) in [(nil, [BrowserZoomAction.zoomIn]), (WebPageWheelAnswer("\"pdf\""), [])] {
            turns.turned(by: 120)
            for _ in 1..<WebPageWheelTurns.patience { XCTAssertEqual(turns.heard([answer]), []) }
            XCTAssertTrue(turns.isWaiting)
            XCTAssertEqual(turns.heard([answer]), expected)
            XCTAssertFalse(turns.isWaiting)
        }
    }

    func testAPickedElementIsNamedByItsSite() {
        let element = BrowserComment(pageURL: "https://example.com/a", target: "button \"Buy\"", selector: "#buy", html: "<b>",
                                     x: 1, y: 2, viewportWidth: 3, viewportHeight: 4)
        XCTAssertEqual(element.chipLabel, "button \"Buy\" · example.com")
        XCTAssertEqual(element.chipHelp, "button \"Buy\"\n#buy\nhttps://example.com/a")
        XCTAssertTrue(BrowserPanelCommand.isEscape(TerminalKeys.Press(key: 0x1B)))
        XCTAssertFalse(BrowserPanelCommand.isEscape(TerminalKeys.Press(key: 0x1B, control: true)))
    }

    func testMarksAreDrawnOnAScreenshot() throws {
        let white = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAMgAAAB4CAIAAAA48Cq8AAAA6ElEQVR42u3SMQ0AAAzDsPIn3XKYtM+GECWFB5EAY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWGAsjIWxwFgYC2OBsTAWxgJjYSyMBcbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsuBgnfDcpeVW71QAAAABJRU5ErkJggg=="))
        let marks = [BrowserAgentMark(label: "e1", box: BrowserAgentBox(x: 10, y: 30, width: 40, height: 20)),
                     BrowserAgentMark(label: "e12", box: BrowserAgentBox(x: 80, y: 2, width: 90, height: 40)),
                     BrowserAgentMark(label: "e3", box: BrowserAgentBox(x: 400, y: 400, width: 10, height: 10))]
        for format in ["png", "jpeg"] {
            let drawn = try XCTUnwrap(WindowsScreenshotMarks.draw(white, format: format, marks: marks, cssWidth: 100))
            XCTAssertEqual(Array(drawn.prefix(3)), format == "png" ? [0x89, 0x50, 0x4E] : [0xFF, 0xD8, 0xFF])
            XCTAssertGreaterThan(drawn.count, white.count)
            let again = try XCTUnwrap(GDIPlus.shared?.picture(drawn))
            defer { GDIPlus.shared?.dispose(again) }
            XCTAssertEqual(GDIPlus.shared?.size(of: again).width, 200)
            if let folder = ProcessInfo.processInfo.environment["YARDLET_TEST_PICTURES"] {
                try drawn.write(to: URL(filePath: folder).appending(path: "marks.\(format)"))
            }
        }
        XCTAssertNil(WindowsScreenshotMarks.draw(Data([1, 2, 3]), format: "png", marks: marks, cssWidth: 100))
    }

    func testWhatAnAgentsTabNeedsReachesThePage() {
        XCTAssertEqual(BrowserHostCommand.drivenByAgent(tab: 5, isDriven: true).page, 5)
        XCTAssertEqual(BrowserHostCommand.fileDialogResult(tab: 5, dialog: 1, paths: nil).page, 5)
    }

    func testAFileFieldTellsWhatItTakes() throws {
        XCTAssertEqual(WebPageRules.fileChooserNode(#"{"frameId":"A","mode":"selectSingle","backendNodeId":12}"#), 12)
        func field(_ attributes: String) -> BrowserFileDialog {
            WebPageRules.fileChooser(3, node: #"{"node":{"attributes":["type","file"\#(attributes)]}}"#)
        }
        XCTAssertEqual(field(""), BrowserFileDialog(id: 3, mode: .open, title: "", defaultPath: "", extensions: []))
        XCTAssertEqual(field(#","multiple","","accept",".png, image/*,.jpg""#).mode, .openMultiple)
        XCTAssertEqual(field(#","multiple","","accept",".PNG, .jpg,application/pdf""#).extensions, ["png", "jpg", "pdf"])
        let pictures = field(#","accept","image/*,.png""#).extensions
        XCTAssertTrue(Set(["png", "jpg", "jpeg", "gif", "webp"]).isSubset(of: pictures))
        XCTAssertEqual(pictures.count, Set(pictures).count)
        XCTAssertFalse(pictures.contains("pdf"))
        for all in ["*/*", ".png,application/x-unheard-of"] { XCTAssertEqual(field(",\"accept\",\"\(all)\"").extensions, []) }
        XCTAssertEqual(field(#","webkitdirectory","","multiple","""#).mode, .openFolder)
        XCTAssertEqual(WebPageRules.fileChooser(3, node: "").mode, .open)
    }

    func testOnlyAFramesOwnSessionHoldsItsFileChooser() {
        XCTAssertEqual(WebPageRules.frameSession(#"{"sessionId":"S1","targetInfo":{"type":"iframe","targetId":"F"}}"#), "S1")
        XCTAssertNil(WebPageRules.frameSession(#"{"sessionId":"S2","targetInfo":{"type":"worker","targetId":"W"}}"#))
        XCTAssertNil(WebPageRules.frameSession(""))
        XCTAssertEqual(WebPageRules.session(#"{"sessionId":"S1","targetId":"F"}"#), "S1")
        XCTAssertNil(WebPageRules.session("{}"))
    }

    func testTheFileChooserOffersTheKindsThePageAccepts() {
        XCTAssertEqual(WindowsFolderPicker.filters(for: ["png", "tar.gz"], offersAll: false),
                       [.init(name: "PNG, TAR.GZ (*.png;*.tar.gz)", pattern: "*.png;*.tar.gz")])
        XCTAssertEqual(WindowsFolderPicker.filters(for: ["pdf"], offersAll: true).map(\.pattern), ["*.pdf", "*.*"])
        XCTAssertEqual(WindowsFolderPicker.filters(for: ["png;*", "a b", ""], offersAll: true), [])
        XCTAssertEqual(WindowsFolderPicker.filters(for: [], offersAll: true), [])
    }

    func testAnAgentsFileIsCopiedFromTheTasksFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Yardlet-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = folder.appending(path: "task", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: task.appending(path: "docs"), withIntermediateDirectories: true)
        try Data("글".utf8).write(to: task.appending(path: "docs/note.txt"))
        try Data("other".utf8).write(to: folder.appending(path: "outside.txt"))
        let path = try BrowserAgentWorkspaceFile.resolve("docs\\note.txt", roots: [task], mode: .open)
        let copy = try BrowserAgentWorkspaceFile.privateCopy(of: path, roots: [task], in: folder.appending(path: "uploads"))
        XCTAssertEqual(try String(contentsOf: URL(filePath: copy), encoding: .utf8), "글")
        XCTAssertNotEqual(copy, path)
        let outside = folder.appending(path: "outside.txt").path(percentEncoded: false)
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.resolve(outside, roots: [task], mode: .open))
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.privateCopy(of: outside, roots: [task], in: folder))
    }

    func testOnlyFoldersOfGoneProfilesAreRemoved() {
        let kept = "Profile-0E2B1A9C-0000-4000-8000-000000000001"
        XCTAssertEqual(WebPageRules.leftProfileFolders([
            "Default", "WV2Profile_default", "WV2Profile_temporary-3ee4", "ShaderCache",
            "WV2Profile_" + kept.lowercased(), "WV2Profile_profile-0e2b1a9c-0000-4000-8000-000000000002"
        ], keeping: [kept]), ["WV2Profile_temporary-3ee4", "WV2Profile_profile-0e2b1a9c-0000-4000-8000-000000000002"])
    }

    func testAListThatCannotBeReadLosesNoNamedProfile() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try XCTUnwrap(UUID(uuidString: "0E2B1A9C-0000-4000-8000-000000000001"))
        let folders = ["Default", "WV2Profile_temporary-3ee4", "WV2Profile_profile-" + id.uuidString.lowercased()]
        for name in folders {
            try FileManager.default.createDirectory(at: WebPageRules.dataFolder(in: root).appending(path: name),
                                                    withIntermediateDirectories: true)
        }
        let list = root.appending(path: "TaskProfiles.json")

        let missing = BrowserTaskProfiles(root: root, profileFolders: WebPageRules.profileFolders)
        XCTAssertFalse(missing.cannotReadList)
        XCTAssertEqual(missing.namedProfiles.map(\.id), [id])

        try Data("{".utf8).write(to: list)
        let damaged = BrowserTaskProfiles(root: root, profileFolders: WebPageRules.profileFolders)
        XCTAssertTrue(damaged.cannotReadList)
        XCTAssertEqual(damaged.namedProfiles.map(\.id), [id])
        XCTAssertEqual(damaged.namedProfiles.first?.name, L10n.string("Profile") + " 1")

        XCTAssertNotNil(damaged.addNamedProfile(name: "Work"))
        let next = BrowserTaskProfiles(root: root, profileFolders: WebPageRules.profileFolders)
        XCTAssertFalse(next.cannotReadList)
        let kept = Set(next.namedProfiles.map { BrowserTaskProfiles.namedFolderPrefix + $0.id.uuidString })
        XCTAssertEqual(WebPageRules.leftProfileFolders(folders, keeping: kept), ["WV2Profile_temporary-3ee4"],
                       "the next start still knows the profile")

        XCTAssertEqual(next.removeNamedProfile(id), [])
        let last = BrowserTaskProfiles(root: root, profileFolders: WebPageRules.profileFolders)
        XCTAssertEqual(last.namedProfiles.map(\.name), ["Work"], "a profile the person deleted doesn't come back")
    }

    func testADeletedProfilesFolderGoesOnceNothingUsesIt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let gone = "Profile-0E2B1A9C-0000-4000-8000-000000000001"
        let folder = "WV2Profile_" + gone.lowercased(), half = folder + ".deleted"
        let others = ["Default", "WV2Profile_profile-0e2b1a9c-0000-4000-8000-000000000002", "WV2Profile_temporary-3ee4"]
        for name in others + [folder] {
            let network = root.appending(path: name).appending(path: "Network", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: network, withIntermediateDirectories: true)
            try Data("signed in".utf8).write(to: network.appending(path: "Cookies"))
        }
        var used: FileHandle? = try FileHandle(forReadingFrom: root.appending(path: folder + "/Network/Cookies"))
        XCTAssertNotNil(used)
        XCTAssertEqual(WebPageRules.removeFolders(of: [gone], in: root), [gone])
        XCTAssertEqual(try used?.readToEnd(), Data("signed in".utf8))
        try used?.close()
        used = nil
        XCTAssertEqual(WebPageRules.removeFolders(of: [gone], in: root), [])
        XCTAssertEqual(Set(BrowserTaskProfiles.contents(of: root)), Set(others))

        try FileManager.default.createDirectory(at: root.appending(path: half), withIntermediateDirectories: true)
        XCTAssertEqual(WebPageRules.leftProfileFolders([half], keeping: []), [half], "a start removes what a quit cut off")
        XCTAssertEqual(WebPageRules.namedProfiles(of: [half, "Default", "WV2Profile_temporary-3ee4"]),
                       ["profile-0e2b1a9c-0000-4000-8000-000000000001.deleted"])
        XCTAssertEqual(WebPageRules.removeFolders(of: [gone], in: root), [])
        XCTAssertEqual(Set(BrowserTaskProfiles.contents(of: root)), Set(others))
    }

    func testATemporaryProfilesChoicesAreForgotten() {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        let choices = WebPageSiteChoices(file: file), profile = BrowserTabProfile(key: UUID().uuidString, kind: .ephemeral)
        choices.setPermission("camera", allowed: true, of: "https://example.test/", profile: profile)
        choices.setPopups(allowed: true, from: "https://example.test/", profile: profile)
        XCTAssertEqual(choices.permission("camera", of: "https://example.test/a", profile: profile), true)
        choices.forget(profile: WebPageRules.profileName(of: profile))
        XCTAssertNil(choices.permission("camera", of: "https://example.test/a", profile: profile))
        XCTAssertFalse(choices.allowsPopups(from: "https://example.test/", profile: profile))
    }

    func testOnlyAnIdleProfilesCachesAreRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let idle = "WV2Profile_profile-0e2b1a9c-0000-4000-8000-000000000001", now = Date()
        let old = now.addingTimeInterval(-9 * 86_400)
        for name in ["Default", idle, "ShaderCache"] {
            for path in ["Cache/Cache_Data/data_0", "Network/Cookies"] {
                let file = root.appending(path: "\(name)/\(path)")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 1, count: 4096).write(to: file)
            }
        }
        let folder = root.appending(path: idle, directoryHint: .isDirectory)
        let items = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        for item in items + [folder] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: item.nativePath)
        }

        let names = WebPageRules.keptProfileFolders(["ShaderCache", "Default", idle, "WV2Profile_temporary-3ee4"])
        XCTAssertEqual(names, ["Default", idle])
        XCTAssertEqual(WebPageRules.cacheFolders(names, openProfiles: nil), names)
        XCTAssertEqual(WebPageRules.cacheFolders(names, openProfiles: ["Default"]), [idle], "the browser runs")
        XCTAssertEqual(WebPageRules.cacheFolders(names, openProfiles: [String(idle.dropFirst("WV2Profile_".count))]), [])
        let chosen = BrowserTaskProfiles.cachesToPrune(BrowserTaskProfiles.cacheUse(in: root, folders: names), now: now)
        XCTAssertEqual(chosen, [idle])
        XCTAssertEqual(BrowserTaskProfiles.pruneCaches(of: chosen, in: root), 1)
        func left(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).nativePath) }
        XCTAssertFalse(left("\(idle)/Cache"))
        XCTAssertTrue(left("\(idle)/Network/Cookies"), "the sign-ins stay")
        XCTAssertTrue(left("Default/Cache"))
    }

    func testYardletsPageMenuEntriesHaveTheirPlaces() {
        let line = WebPageMenu.Entry(name: "", isLine: true)
        func spots(_ entries: [WebPageMenu.Entry]) -> [Int] { WebPageMenu.spots(in: entries).map(\.index) }
        func entries(_ names: String...) -> [WebPageMenu.Entry] { names.map { $0 == "-" ? line : WebPageMenu.Entry(name: $0) } }
        XCTAssertEqual(spots(entries("back", "reload", "-", "print", "-", "inspectElement")), [0, 0, 5])
        XCTAssertEqual(spots(entries("copy", "print", "-", "inspectElement")), [0, 2, 3])
        XCTAssertEqual(spots(entries("cut", "copy", "paste")), [0, 3, 3])
        XCTAssertEqual(spots(entries("copy", "inspectElement")), [0, 1, 1])
        XCTAssertEqual(spots([]), [0, 0, 0])
    }

    func testWebView2sOwnPageMenuEntriesAreNotDoubled() {
        let link = BrowserContextMenu(id: 0, x: 0, y: 0, items: [], linkURL: "https://example.com/a",
                                      sourceURL: "https://example.com/b.png", selectionText: "some words", isImage: true)
        let actions = BrowserPageMenuAction.actions(for: link, pageURL: "https://example.com")
        XCTAssertEqual(actions.filter { BrowserPageOffers.place(of: $0) == .first },
                       [.openLinkInNewTab("https://example.com/a"), .openImageInNewTab("https://example.com/b.png")])
        XCTAssertEqual(actions.filter { BrowserPageOffers.place(of: $0) == .afterEditing }, [.searchWeb("some words")])
        XCTAssertEqual(actions.filter { BrowserPageOffers.place(of: $0) == nil }.count, 3)
    }

    func testAPermissionIsKeptForItsSite() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "SiteChoices.json")
        try Data(#"{"Default":{"popups":["https://example.com"]}}"#.utf8).write(to: file)
        let choices = WebPageSiteChoices(file: file)
        XCTAssertTrue(choices.allowsPopups(from: "https://example.com", profile: nil))
        XCTAssertNil(choices.permission("camera", of: "https://example.com", profile: nil))
        choices.setPermission("camera", allowed: true, of: "https://example.com/a", profile: nil)
        choices.setPermission("geolocation", allowed: false, of: "https://example.com", profile: nil)
        StateFileWriter.shared.flush()
        let read = WebPageSiteChoices(file: file)
        XCTAssertEqual(read.permission("camera", of: "https://example.com", profile: nil), true)
        XCTAssertEqual(read.permission("geolocation", of: "https://example.com", profile: nil), false)
        XCTAssertNil(read.permission("camera", of: "https://other.example", profile: nil))
        read.allowApp(scheme: "zoommtg", from: "https://meet.example", profile: nil)
        XCTAssertFalse(read.keepsAnswers(of: "https://other.example", profile: nil))
        for site in ["https://example.com/room?a=1", "https://meet.example/"] {
            XCTAssertTrue(read.keepsAnswers(of: site, profile: nil))
            read.forgetAnswers(of: site, profile: nil)
            XCTAssertFalse(read.keepsAnswers(of: site, profile: nil))
        }
        XCTAssertNil(read.permission("geolocation", of: "https://example.com", profile: nil))
        XCTAssertFalse(read.opensApp(for: "zoommtg://join", from: "https://meet.example", profile: nil))
        XCTAssertTrue(read.allowsPopups(from: "https://example.com", profile: nil), "pop-ups have their own switch")
    }

    func testAnotherAppIsNamedAsWindowsNamesIt() {
        let apps = WindowsExternalApps()
        XCTAssertNotNil(apps.appName(for: URL(string: "https://example.com")!))
        XCTAssertNil(apps.appName(for: URL(string: "yardlet-no-such-scheme:a")!))
        XCTAssertNil(apps.appName(for: URL(string: "\(WindowsLinkProtocol.scheme)://pair")!))
    }
}
