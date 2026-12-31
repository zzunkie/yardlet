import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostBrowserTests: XCTestCase {
    private func name(_ key: Int32, control: Bool = false, shift: Bool = false, inField: Bool = true) -> String? {
        let press = TerminalKeys.Press(key: key, control: control, shift: shift)
        guard case let .press(name)? = RemotePageKeys.action(for: press, inField: inField) else { return nil }
        return name
    }

    func testWindowsKeysBecomeTheKeysAHostTakes() {
        XCTAssertEqual(name(0x41, control: true), "Meta+a")
        XCTAssertEqual(name(0x5A, control: true), "Meta+z")
        XCTAssertEqual(name(0x59, control: true), "Shift+Meta+z")
        XCTAssertEqual(name(0x5A, control: true, shift: true), "Shift+Meta+z")
        XCTAssertEqual(name(0x08, control: true), "Alt+Backspace")
        XCTAssertEqual(name(0x2E, control: true), "Alt+Delete")
        XCTAssertEqual(name(0x25, control: true, shift: true), "Shift+Alt+ArrowLeft")
        XCTAssertEqual(name(0x24), "Meta+ArrowLeft")
        XCTAssertEqual(name(0x23, shift: true), "Shift+Meta+ArrowRight")
        XCTAssertEqual(name(0x24, control: true), "Meta+ArrowUp")
        XCTAssertEqual(name(0x24, inField: false), "Home")
        XCTAssertEqual(name(0x23, control: true, inField: false), "End")
        XCTAssertEqual(name(0x0D, shift: true), "Shift+Enter")
        XCTAssertNil(name(0x0D, control: true))
        XCTAssertNil(name(0x42))
        XCTAssertNil(RemotePageKeys.action(for: .init(key: 0x25, alt: true), inField: true))
    }

    func testAPageShownInTwoWindowsEndsWithTheLastOne() {
        let browser = RemoteBrowserModel(), first = UUID(), second = UUID(), other = UUID()
        var ended = 0, fitted: [String] = []
        browser.send = { request, _ in
            if case .unwatchTab = request { ended += 1 }
        }
        browser.enter(first, taskID: "task") { fitted.append("first") }
        browser.enter(second, taskID: "task") { fitted.append("second") }
        browser.enter(other, taskID: "another task") { fitted.append("other") }
        browser.show(taskID: "task")
        browser.leave(first)
        XCTAssertEqual(browser.taskID, "task")
        XCTAssertEqual(fitted, ["second"], "the page takes the size of the window that is left")
        browser.leave(other)
        XCTAssertEqual(browser.taskID, "task", "another task's window doesn't end this one")
        XCTAssertEqual(ended, 0)
        browser.leave(second)
        XCTAssertNil(browser.taskID)
        XCTAssertEqual(ended, 1)
        browser.leave(second)
        XCTAssertEqual(ended, 1)
    }

    private func picture(_ number: Int, of tab: String = "tab", in task: String = "task") -> RemoteEvent {
        var event = RemoteEvent(.tabFrame)
        (event.taskId, event.tabId, event.frame, event.image) = (task, tab, number, Data([UInt8(number)]))
        return event
    }

    private func list(_ tabs: [String], in task: String = "task") -> RemoteEvent {
        var event = RemoteEvent(.browserTabsChanged)
        (event.taskId, event.tabs) = (task, tabs.map { RemoteBrowserTab(tabId: $0) })
        return event
    }

    func testATabShownBeforeShowsItsLastPictureUntilTheNextComes() async throws {
        let browser = RemoteBrowserModel()
        browser.standInLimit = .milliseconds(30)
        var asked: [((RemoteResponse) -> Void)?] = []
        browser.send = { request, answer in
            if case .watchTab = request { asked.append(answer) }
        }
        func see(_ event: RemoteEvent) throws {
            browser.receive(event)
            browser.drew(try XCTUnwrap(browser.frame))
        }
        browser.show(taskID: "task", tabID: "one")
        browser.receive(list(["one", "two"]))
        XCTAssertNil(browser.standIn)
        try see(picture(1, of: "one"))
        browser.show(taskID: "task", tabID: "two")
        XCTAssertNil(browser.frame)
        XCTAssertNil(browser.standIn, "a tab never shown has none")
        try see(picture(2, of: "two"))
        browser.show(taskID: "task", tabID: "one")
        XCTAssertNil(browser.frame, "the picture that stands in takes no clicks")
        XCTAssertEqual(browser.standIn?.number, 1)
        XCTAssertFalse(browser.takesInput(on: browser.standIn))
        XCTAssertNil(browser.pagePoint(x: 1, y: 1, drawnWidth: 10))
        try see(picture(3, of: "one"))
        XCTAssertEqual(browser.frame?.number, 3)
        XCTAssertTrue(browser.takesInput(on: browser.frame))
        browser.receive(picture(8, of: "one"))
        XCTAssertNil(browser.standIn)

        browser.hide()
        XCTAssertNil(browser.frame)
        XCTAssertNil(browser.standIn)
        browser.show(taskID: "task")
        XCTAssertNil(browser.standIn, "nobody knows yet which tab the host shows")
        var response = RemoteResponse(re: "watch")
        (response.tabs, response.tabId) = ([RemoteBrowserTab(tabId: "one"), RemoteBrowserTab(tabId: "two")], "two")
        asked.last??(response)
        XCTAssertEqual(browser.standIn?.number, 2)
        for _ in 0..<100 where browser.standIn != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(browser.standIn, "a page that doesn't come isn't covered by an old one for long")
        XCTAssertFalse(browser.isPictureLate)

        browser.show(taskID: "other", tabID: "one")
        XCTAssertNil(browser.standIn, "another task's tab")
        browser.show(taskID: "task", tabID: "one")
        XCTAssertEqual(browser.standIn?.number, 3, "a picture that was held back isn't kept")
        try see(picture(4, of: "one"))
        browser.receive(list(["two"]))
        XCTAssertEqual(browser.tabID, "two")
        browser.show(taskID: "task", tabID: "one")
        XCTAssertNil(browser.standIn, "a closed tab's picture is dropped")
    }

    func testATabTheAgentClosesStaysInSightUntilTheNextOneComes() async throws {
        let browser = RemoteBrowserModel()
        browser.closedPageLimit = .milliseconds(30)
        browser.canControlTabs = true
        browser.send = { _, _ in }
        func see(_ number: Int, of tab: String) throws {
            browser.receive(picture(number, of: tab))
            browser.drew(try XCTUnwrap(browser.frame))
        }
        browser.show(taskID: "task", tabID: "one")
        browser.receive(list(["one", "two", "three", "four"]))
        try see(1, of: "one")
        browser.receive(list(["two", "three", "four"]))
        XCTAssertEqual(browser.tabID, "two")
        XCTAssertNil(browser.frame)
        XCTAssertEqual(browser.standIn?.number, 1)
        XCTAssertFalse(browser.takesInput(on: browser.standIn))
        browser.receive(picture(2, of: "two"))
        XCTAssertNil(browser.standIn)
        browser.drew(try XCTUnwrap(browser.frame))

        browser.receive(list(["three", "four"]))
        XCTAssertEqual(browser.standIn?.number, 2)
        for _ in 0..<100 where browser.standIn != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(browser.standIn, "the closed page doesn't stay for long")
        try see(3, of: "three")
        browser.receive(list(["three", "five", "four"]))
        browser.closeTabs(["three", "five"], in: "task")
        browser.receive(list(["four"]))
        XCTAssertEqual(browser.tabID, "four")
        XCTAssertNil(browser.standIn, "tabs closed here go at once")
        try see(4, of: "four")
        browser.receive(list([]))
        XCTAssertNil(browser.standIn, "no tab is left")
    }

    func testATabThatCannotBeClosedFromAnotherPageIsTold() {
        let browser = RemoteBrowserModel()
        (browser.hostName, browser.canControlTabs) = ("Mac", true)
        var told: [String] = [], refusals: [String: RemoteError] = [:], asked: [String] = []
        browser.send = { request, answer in
            let name = switch request {
            case .watchTab: "watch"
            case let .closeTab(_, tab): tab
            default: "other"
            }
            asked.append(name)
            answer?(refusals[name].map { .failure(name, $0) } ?? RemoteResponse(re: name))
        }
        browser.closeTabs(["one"], in: "task") { told.append($0) }
        XCTAssertEqual(told, [])
        refusals["one"] = RemoteError(.notFound)
        browser.closeTabs(["one"], in: "task") { told.append($0) }
        XCTAssertEqual(told, [], "the tab is gone, as asked")
        refusals["one"] = RemoteError(.internal)
        browser.closeTabs(["one", "two"], in: "task") { told.append($0) }
        XCTAssertEqual(told, [L10n.format("%@ couldn't do that.", "Mac")])
        refusals["watch"] = RemoteError(.unavailable)
        asked = []
        browser.closeTabs(["one", "two"], in: "task") { told.append($0) }
        XCTAssertEqual(told.last, L10n.format("Can't reach %@ right now.", "Mac"))
        XCTAssertEqual(told.count, 2)
        XCTAssertFalse(asked.contains("one"))
        XCTAssertNil(browser.refusal, "another page's bar doesn't tell it later")
    }

    private final class Line {
        var inputs: [RemoteTabInput] = []
        var answers: [((RemoteResponse) -> Void)?] = []

        func answer(_ error: RemoteError? = nil) {
            guard !answers.isEmpty else { return }
            answers.removeFirst()?(error.map { .failure("input", $0) } ?? RemoteResponse(re: "input"))
        }
    }

    private func pageShown() -> (RemoteBrowserModel, Line) {
        let browser = RemoteBrowserModel(), line = Line()
        browser.hostName = "Mac"
        browser.send = { request, answer in
            guard case let .tabInput(_, _, input) = request else { return }
            line.inputs.append(input)
            line.answers.append(answer)
        }
        browser.show(taskID: "task", tabID: "one")
        browser.receive(list(["one", "two"]))
        return (browser, line)
    }

    func testWhatIsTypedWhileTheLineIsAwayIsToldUntilTheNextClick() {
        let (browser, line) = pageShown()
        let lost = L10n.format("What you just typed or clicked may not have reached %@.", "Mac")
        browser.input(.text("a"))
        line.answer(RemoteHostModel.notConnected)
        XCTAssertEqual(browser.refusal, lost)
        browser.input(.text("b"))
        line.answer()
        browser.input(.key("Backspace"))
        line.answer()
        XCTAssertEqual(browser.refusal, lost, "letters that arrive later don't bring the lost ones back")
        browser.input(.click(x: 5, y: 7))
        line.answer()
        XCTAssertNil(browser.refusal)

        for press in [RemoteTabInput.key("Enter"), .click(x: 1, y: 2),
                      RemoteTabInput(kind: .mouse, x: 1, y: 2, action: "up")] {
            browser.input(press)
            line.answer(RemoteHostModel.notConnected)
            XCTAssertEqual(browser.refusal, lost)
            browser.refusal = nil
        }
    }

    func testAPageThatWentOnLeavesNoWordsBehind() {
        let (browser, line) = pageShown()
        for error in [RemoteError.pageMoved, .watchEnded, .notWatched] {
            browser.input(.key("Enter"))
            line.answer(error)
            XCTAssertNil(browser.refusal, error.message)
        }
        XCTAssertEqual(line.inputs.count, 3)
        browser.input(RemoteTabInput(kind: .mouse, x: 5, y: 7, action: "move"))
        line.answer(RemoteHostModel.notConnected)
        XCTAssertNil(browser.refusal, "nothing of the person's is lost with a move")
        browser.input(.click(x: 5, y: 7))
        line.answer(.pageMoved)
        XCTAssertNil(browser.refusal)
        XCTAssertEqual(line.inputs.last, RemoteTabInput(kind: .mouse, x: 5, y: 7, action: "up"),
                       "the button may still be down in the page")
        line.answer(.pageMoved)
        XCTAssertEqual(line.inputs.count, 6, "it is let go once")
        browser.input(.click(x: 5, y: 7))
        browser.input(RemoteTabInput(kind: .mouse, x: 8, y: 9, action: "down"))
        line.answer(.pageMoved)
        XCTAssertEqual(line.inputs.last?.action, "down", "a drag begun since isn't let go")
        line.answer()

        let window = RemoteError(.notAllowed, "A file chooser window is open on the Mac")
        browser.input(.click(x: 5, y: 7))
        line.answer(window)
        XCTAssertEqual(browser.refusal, RemoteBrowserModel.refusal(window, host: "Mac"))
        browser.input(.click(x: 5, y: 7))
        line.answer()
        XCTAssertNil(browser.refusal, "a press that was taken shows that nothing waits there any more")
        browser.input(.click(x: 5, y: 7))
        line.answer(window)
        browser.input(RemoteTabInput(kind: .mouse, x: 8, y: 9, action: "down"))
        line.answer()
        XCTAssertNotNil(browser.refusal, "nothing changes under a drag")
        browser.input(RemoteTabInput(kind: .mouse, x: 9, y: 9, action: "up"))
        line.answer()
        XCTAssertNil(browser.refusal)
        let silent = RemoteError(.unavailable, "The page cannot be read now")
        browser.input(.text("a"))
        line.answer(silent)
        browser.input(.text("b"))
        line.answer()
        XCTAssertEqual(browser.refusal, RemoteBrowserModel.refusal(silent, host: "Mac"), "the word before is still missing")
        browser.input(.click(x: 5, y: 7))
        line.answer(window)
        browser.select("two")
        XCTAssertNil(browser.refusal, "another tab has nothing to do with it")
        browser.input(.click(x: 5, y: 7))
        browser.select("one")
        line.answer(window)
        XCTAssertNil(browser.refusal, "an answer that comes after the change of tab")
    }

    func testADragAndAHeldKeyDontPileUp() {
        let (browser, line) = pageShown()
        func move(_ x: Double) -> RemoteTabInput { RemoteTabInput(kind: .mouse, x: x, y: 1, button: "left", action: "move") }
        let ahead = RemoteBrowserModel.movesAhead
        for x in 0..<20 { browser.input(move(Double(x))) }
        XCTAssertEqual(line.inputs.map(\.x), (0..<ahead).map { Double($0) })
        line.answer()
        XCTAssertEqual(line.inputs.last?.x, 19, "only the newest place counts")
        browser.input(move(30))
        browser.input(RemoteTabInput(kind: .mouse, x: 31, y: 1, action: "up"))
        XCTAssertEqual(line.inputs.suffix(2).map(\.x), [30, 31], "the last place goes before the release")
        while !line.answers.isEmpty { line.answer() }
        XCTAssertEqual(line.inputs.count, ahead + 3)

        for _ in 0..<RemoteBrowserModel.keysAhead {
            XCTAssertFalse(browser.keysPileUp)
            browser.input(.key("Backspace"))
        }
        XCTAssertTrue(browser.keysPileUp)
        line.answer()
        XCTAssertFalse(browser.keysPileUp)
    }

    func testOnlyTheLastPicturesOfAFewTabsAreKept() {
        let browser = RemoteBrowserModel(), count = RemoteBrowserModel.lastPictureLimit + 2
        browser.show(taskID: "task", tabID: "1")
        browser.receive(list((1...count).map(String.init)))
        for number in 1...count {
            browser.show(taskID: "task", tabID: "\(number)")
            browser.receive(picture(number, of: "\(number)"))
            if let frame = browser.frame { browser.drew(frame) }
        }
        browser.show(taskID: "task", tabID: "1")
        XCTAssertNil(browser.standIn)
        browser.show(taskID: "task", tabID: "\(count - 1)")
        XCTAssertEqual(browser.standIn?.number, count - 1)
    }

    func testPicturesNobodySeesAreAnsweredOnceSomebodyDoes() {
        let browser = RemoteBrowserModel(), first = UUID(), second = UUID()
        var answered: [Int] = [], sent: [String] = []
        browser.send = { request, _ in
            sent.append(request.type)
            if case let .tabFrameAck(_, _, number) = request { answered.append(number) }
        }
        browser.enter(first, taskID: "task") {}
        browser.enter(second, taskID: "task") {}
        browser.show(taskID: "task", tabID: "tab")
        browser.receive(picture(1))
        XCTAssertEqual(answered, [1], "a pane that hasn't looked yet counts as seen")
        browser.setSeen(true, in: first)
        browser.setSeen(false, in: second)
        browser.receive(picture(2))
        XCTAssertEqual(answered, [1, 2], "one of its windows is seen")
        browser.setSeen(false, in: first)
        browser.receive(picture(3))
        browser.receive(picture(4))
        XCTAssertEqual(answered, [1, 2])
        XCTAssertEqual(browser.frame?.number, 4, "what came is kept")
        browser.receive(picture(9, of: "other tab"))
        XCTAssertEqual(answered, [1, 2, 9])
        browser.setSeen(true, in: second)
        XCTAssertEqual(answered, [1, 2, 9, 4], "the last answer covers the ones before it")
        browser.setSeen(true, in: second)
        XCTAssertEqual(answered.count, 4)

        browser.setSeen(false, in: second)
        browser.receive(picture(5))
        browser.show(taskID: "task", tabID: "next")
        XCTAssertEqual(answered.last, 5, "another tab doesn't wait for this one's answer")
        browser.receive(picture(6, of: "next"))
        XCTAssertEqual(answered.last, 5)
        sent = []
        browser.leave(first)
        browser.leave(second)
        XCTAssertEqual(sent, ["tabFrameAck", "unwatchTab"])
        XCTAssertEqual(answered.last, 6)

        browser.show(taskID: "task", tabID: "tab")
        browser.receive(picture(7))
        XCTAssertEqual(answered.last, 7, "a closed window's sight is forgotten")

        browser.enter(first, taskID: "task") {}
        browser.enter(second, taskID: "another task") {}
        browser.setSeen(true, in: second)
        browser.setSeen(false, in: first)
        browser.receive(picture(8))
        XCTAssertEqual(answered.last, 7, "the window of another task doesn't count")
        browser.show(taskID: "another task", tabID: "tab")
        XCTAssertEqual(answered.last, 8)
        browser.receive(picture(9, in: "another task"))
        XCTAssertEqual(answered.last, 9)
    }

    func testAPageStaysWhenTheHostsOwnWindowMovesOn() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let main = UUID()
        model.select(.task("first"))
        model.showTask("first", in: main)
        model.browser.show(taskID: "first")
        model.select(.newTask)
        XCTAssertEqual(model.browser.taskID, "first", "the main window still shows it")
        model.select(.task("second"))
        XCTAssertEqual(model.browser.taskID, "first")
        model.hideTasks(in: main)
        XCTAssertNil(model.browser.taskID)
        model.browser.show(taskID: "second")
        model.select(.task("third"))
        XCTAssertEqual(model.browser.taskID, "third", "a page nobody else shows goes along")
        model.select(.newTask)
        XCTAssertNil(model.browser.taskID)
    }

    func testCopyCutAndPasteAreTheirOwnActions() {
        func action(_ key: Int32, control: Bool = false, shift: Bool = false) -> RemotePageKeys.Action? {
            RemotePageKeys.action(for: .init(key: key, control: control, shift: shift), inField: true)
        }
        XCTAssertEqual(action(0x43, control: true), .copy)
        XCTAssertEqual(action(0x2D, control: true), .copy)
        XCTAssertEqual(action(0x58, control: true), .cut)
        XCTAssertEqual(action(0x2E, shift: true), .cut)
        XCTAssertEqual(action(0x56, control: true), .paste)
        XCTAssertEqual(action(0x2D, shift: true), .paste)
        XCTAssertNil(action(0x43))
    }

    func testAHostAcceptsEveryKeyThisPCSends() throws {
        let named: [Int32] = [0x08, 0x09, 0x0D, 0x1B, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2E, 0x41, 0x59, 0x5A]
        var count = 0
        for key in named {
            for (control, shift, inField) in [(false, false, true), (false, false, false), (true, false, true), (false, true, true),
                                              (true, true, true), (true, true, false)] {
                guard let name = name(key, control: control, shift: shift, inField: inField) else { continue }
                let press = try XCTUnwrap(BrowserAgentKeyPress.parse(name), name)
                XCTAssertTrue(RemoteTabBridge.allows(press), name)
                if name.contains("Meta+") || name.contains("Alt+") { XCTAssertFalse(press.macEditingCommands.isEmpty, name) }
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 40)
    }

    func testClicksCloseTogetherCountUp() {
        var clicks = RemotePageClicks()
        let start = ContinuousClock.now
        func click(_ x: Double, after pause: Int) -> Int {
            clicks.count(x: x, y: 10, at: start + .milliseconds(pause), within: .milliseconds(500))
        }
        XCTAssertEqual(click(10, after: 0), 1)
        XCTAssertEqual(click(12, after: 200), 2)
        XCTAssertEqual(click(12, after: 400), 3)
        XCTAssertEqual(click(12, after: 600), 1)
        XCTAssertEqual(click(40, after: 700), 1)
        XCTAssertEqual(click(40, after: 1_500), 1)
    }

    func testAPageIsShownWholeAtTheTop() throws {
        let wide = try XCTUnwrap(RemotePageFit(width: 1_280, height: 800, area: (640, 900)))
        XCTAssertEqual([wide.left, wide.width, wide.height], [0, 640, 400])
        XCTAssertNil(wide.point(x: 10, y: 401))
        let tall = try XCTUnwrap(RemotePageFit(width: 400, height: 800, area: (640, 400)))
        XCTAssertEqual([tall.left, tall.width, tall.height], [220, 200, 400])
        XCTAssertEqual(tall.point(x: 230, y: 20)?.x, 10)
        XCTAssertNil(tall.point(x: 100, y: 20))
        XCTAssertNil(RemotePageFit(width: 0, height: 800, area: (640, 400)))
    }

    func testAPageStaysInItsPlaceWhenAPictureLeavesTheScrollBarOut() throws {
        func fit(_ width: Double, _ height: Double, in area: (Double, Double), _ sheet: RemotePageSheet) throws -> [Double] {
            let fit = try XCTUnwrap(RemotePageFit(width: width, height: height, area: area, sheet: sheet))
            return [fit.left, fit.width, fit.height]
        }
        let whole = (600.0, 900.0)
        var sheet = RemotePageSheet()
        sheet.take((600, 900), area: whole)
        XCTAssertEqual(try fit(600, 900, in: whole, sheet), [0, 600, 900])
        sheet.take((585, 900), area: whole)
        XCTAssertEqual(try fit(585, 900, in: whole, sheet), [0, 585, 900])
        sheet.take((585, 885), area: whole)
        XCTAssertEqual(try fit(585, 885, in: whole, sheet), [0, 585, 885])
        sheet.take((500, 900), area: whole)
        XCTAssertEqual(try fit(500, 900, in: whole, sheet), [50, 500, 900])
        sheet.take((600, 900), area: whole)
        XCTAssertEqual(try fit(595, 900, in: whole, sheet), [2.5, 595, 900])
        XCTAssertEqual(try fit(585, 900, in: (585, 900), sheet), [0, 585, 900])

        let half = (640.0, 900.0)
        sheet.take((1_280, 800), area: half)
        sheet.take((1_265, 800), area: half)
        XCTAssertEqual(try fit(1_265, 800, in: half, sheet), [0, 632.5, 400])
    }

    func testAPageStandsWhereTheSizeThatWasAskedForPutsIt() throws {
        var sheet = RemotePageSheet()
        sheet.asked = (600, 900)
        let area = (600.0, 900.0)
        for bar in [15.0, 6, 8, 30] {
            let fit = try XCTUnwrap(RemotePageFit(width: 600 - bar, height: 900, area: area, sheet: sheet))
            XCTAssertEqual([fit.left, fit.width, fit.height], [0, 600 - bar, 900], "no picture with a bar came before")
            XCTAssertEqual(fit.point(x: 598, y: 10)?.x, 598, "the bar is a part of the page")
            XCTAssertNil(fit.point(x: 601, y: 10))
        }
        let narrow = try XCTUnwrap(RemotePageFit(width: 500, height: 900, area: area, sheet: sheet))
        XCTAssertEqual([narrow.left, narrow.width], [50, 500])
        XCTAssertNil(narrow.point(x: 560, y: 10))
        sheet.take((600, 900), area: area)
        sheet.asked = (585, 900)
        let lower = try XCTUnwrap(RemotePageFit(width: 585, height: 900, area: (585, 860), sheet: sheet))
        XCTAssertEqual(lower.left, 13, accuracy: 0.01, "a page of the new size stands in the middle")
        sheet.asked = (600, 899)
        let shorter = try XCTUnwrap(RemotePageFit(width: 585, height: 899, area: area, sheet: sheet))
        XCTAssertEqual(shorter.left, 0)
    }

    func testAPressCountsInThePictureThatIsShown() {
        let browser = RemoteBrowserModel()
        XCTAssertNil(browser.pagePoint(x: 10, y: 10, drawnWidth: 640, pageWidth: 1_280))
        browser.show(taskID: "task", tabID: "tab")
        var event = RemoteEvent(.tabFrame)
        (event.taskId, event.tabId, event.frame, event.image) = ("task", "tab", 1, Data([1]))
        (event.width, event.height, event.viewportWidth, event.viewportHeight) = (1_265, 800, 1_265, 800)
        browser.receive(event)
        XCTAssertEqual(browser.pagePoint(x: 640, y: 10, drawnWidth: 640, pageWidth: 1_280)?.x, 1_280)
        XCTAssertEqual(browser.pagePoint(x: 640, y: 10, drawnWidth: 640)?.x, 1_265)
    }

    func testAPictureHoldsThePageWithItsScrollBars() {
        XCTAssertEqual(RemoteTabBridge.withScrollBar(1_265, whole: 1_280), 1_280)
        XCTAssertEqual(RemoteTabBridge.withScrollBar(605.33, whole: 605), 605.33)
        XCTAssertEqual(RemoteTabBridge.withScrollBar(1_265, whole: nil), 1_265)
        XCTAssertEqual(RemoteTabBridge.withScrollBar(1_265, whole: 9_000), 1_265)
    }

    private func browser(_ tabs: [RemoteBrowserTab], task: String) -> RemoteBrowserModel {
        let browser = RemoteBrowserModel()
        var event = RemoteEvent(.browserTabsChanged)
        event.taskId = task
        event.tabs = tabs
        browser.receive(event)
        return browser
    }

    func testTheTabAHostsAgentUsesIsShownInTheRailWhileATurnRuns() {
        let task = UUID().uuidString, mine = UUID().uuidString, its = UUID().uuidString
        let browser = browser([.init(tabId: mine, title: "Mine", active: true), .init(tabId: its, title: "Docs")], task: task)
        func list(_ tabs: [RemoteBrowserTab]) {
            var event = RemoteEvent(.browserTabsChanged)
            event.taskId = task
            event.tabs = tabs
            browser.receive(event)
        }
        XCTAssertNil(browser.agentTab(of: task))
        list([.init(tabId: mine, title: "Mine"), .init(tabId: its, title: "Docs", agentDriving: true)])
        XCTAssertEqual(browser.agentTab(of: task)?.tabId, its)
        list([.init(tabId: mine, title: "Mine", active: true), .init(tabId: its, title: "Guide")])
        XCTAssertEqual(browser.agentTab(of: task)?.title, "Guide", "the agent only paused")
        XCTAssertNil(browser.agentTab(of: UUID().uuidString))
        list([.init(tabId: mine, title: "Mine", active: true)])
        XCTAssertNil(browser.agentTab(of: task))

        func card(_ tabID: String?, _ title: String?, isTurnRunning: Bool = true, panelShowsBrowser: Bool = false) -> SessionRailPreview? {
            .hostBrowser(tabID: tabID, title: title, isTurnRunning: isTurnRunning, panelShowsBrowser: panelShowsBrowser)
        }
        XCTAssertEqual(card(its, "Guide"), SessionRailPreview(source: .hostBrowser(tabID: its), caption: "Guide"))
        XCTAssertEqual(card(its, " ")?.caption, L10n.string("Browser"))
        XCTAssertNil(card(nil, nil))
        XCTAssertNil(card(its, "Guide", isTurnRunning: false))
        XCTAssertNil(card(its, "Guide", panelShowsBrowser: true))
    }

    func testThePanelKeepsTheTabsOfItsHost() {
        let task = UUID().uuidString, first = UUID().uuidString, second = UUID().uuidString, gone = UUID().uuidString
        let browser = browser([.init(tabId: first, title: "One"), .init(tabId: second, title: "Two", active: true)], task: task)
        let before = TaskSurfaceNavigationProjection.PanelState(
            trailingSurfaceID: "browser:" + gone, trailingTabs: ["files", "browser:" + gone],
            recentTrailingTabs: ["browser:" + gone, "files"])
        let after = browser.panels(before, holdingTabsOf: task)
        XCTAssertEqual(after.trailingTabs, ["files", "browser:" + second, "browser:" + first])
        XCTAssertEqual(after.trailingSurfaceID, "files")
        XCTAssertEqual(browser.panels(after, holdingTabsOf: task), after)
        XCTAssertEqual(browser.surfaceTabs(for: task).map(\.title), ["One", "Two"])
        XCTAssertNil(browser.watchedSurface(in: task))
    }

    func testTheNewTabScreenGivesWayToTheTabsOfItsHost() {
        let task = UUID().uuidString, first = UUID().uuidString, second = UUID().uuidString
        let launcher = TaskSurfaceNavigationProjection.launcherID
        let unfolded = TaskSurfaceNavigationProjection.PanelState(trailingSurfaceID: launcher)
        XCTAssertEqual(RemoteBrowserModel().panels(unfolded, holdingTabsOf: task).trailingSurfaceID, launcher)
        let browser = browser([.init(tabId: first), .init(tabId: second, active: true)], task: task)
        let listed = browser.panels(unfolded, holdingTabsOf: task)
        XCTAssertEqual(listed.trailingSurfaceID, "browser:" + second)
        let asked = TaskSurfaceNavigationProjection.showing(launcher, in: listed)
        XCTAssertEqual(browser.panels(asked, holdingTabsOf: task).trailingSurfaceID, launcher, "a new tab the person asked for stays")
    }

    func testAPanelListsItsTasksTabsWhileAnotherWindowShowsAnotherTask() {
        let browser = RemoteBrowserModel()
        browser.listsTabs = true
        var asked: [(request: RemoteRequest, answer: ((RemoteResponse) -> Void)?)] = []
        browser.send = { asked.append(($0, $1)) }
        func listed(_ tab: String, watching: String? = nil) -> RemoteResponse {
            var response = RemoteResponse(re: "list")
            response.tabs = [RemoteBrowserTab(tabId: tab)]
            response.tabId = watching
            return response
        }
        func lists(_ task: String) -> Bool {
            if case .watchTab(task, nil, nil, nil, _, true, _)? = asked.last?.request { true } else { false }
        }
        browser.follow("first")
        XCTAssertTrue(lists("first"))
        browser.listTabs(of: "second")
        XCTAssertTrue(lists("second"))
        asked.last?.answer?(listed("page"))
        XCTAssertEqual(browser.tabs(for: "second").map(\.tabId), ["page"])
        let known = asked.count
        browser.listTabs(of: "second")
        XCTAssertEqual(asked.count, known, "a list that is followed is not asked for again")

        browser.show(taskID: "first", tabID: "watched")
        asked.last?.answer?(listed("watched", watching: "watched"))
        browser.listTabs(of: "third")
        XCTAssertTrue(lists("third"))
        asked.last?.answer?(listed("other"))
        XCTAssertEqual(browser.tabs(for: "third").map(\.tabId), ["other"])
        XCTAssertEqual(browser.taskID, "first")
        guard case .watchTab("first", "watched", _, _, _, false, _)? = asked.last?.request else {
            return XCTFail("the other window's page is watched again")
        }
    }

    func testAPanelSaysWhyItShowsNoPage() async throws {
        let browser = RemoteBrowserModel()
        browser.pictureLimit = .milliseconds(20)
        var asked: [(request: RemoteRequest, answer: ((RemoteResponse) -> Void)?)] = []
        browser.send = { asked.append(($0, $1)) }
        func cover(isConnected: Bool = true, isShortlyAway: Bool = false) -> RemoteBrowserModel.Cover {
            browser.cover(isConnected: isConnected, isShortlyAway: isShortlyAway, hasPicture: browser.frame != nil)
        }
        func goneForAMoment() -> RemoteBrowserModel.Cover { cover(isConnected: false, isShortlyAway: true) }
        func answer(_ tabs: [RemoteBrowserTab], watching: String? = nil) {
            var response = RemoteResponse(re: "watch")
            response.tabs = tabs
            response.tabId = watching
            asked.last?.answer?(response)
        }
        browser.show(taskID: "task")
        XCTAssertEqual(cover(), .loading)
        XCTAssertEqual(cover(isConnected: false), .away)
        asked.last?.answer?(.failure("watch", RemoteError(.unavailable, "")))
        XCTAssertEqual(cover(), .unlisted, "tabs that couldn't be read aren't called none")
        XCTAssertEqual(goneForAMoment(), .loading, "the loss is why they couldn't be read")
        XCTAssertEqual(cover(isConnected: false), .away)

        browser.tryAgain()
        XCTAssertEqual(cover(), .loading)
        guard case .unwatchTab("task")? = asked.dropLast().last?.request else {
            return XCTFail("the host forgets what it sent, so that it sends the picture anew")
        }
        answer([])
        XCTAssertEqual(cover(), .noTabs)
        XCTAssertEqual(goneForAMoment(), .noTabs)
        XCTAssertEqual(cover(isConnected: false), .away)

        browser.show(taskID: "task", tabID: "page")
        answer([RemoteBrowserTab(tabId: "page")], watching: "page")
        XCTAssertEqual(cover(), .loading)
        XCTAssertEqual(goneForAMoment(), .loading)
        for _ in 0..<100 where cover() != .late { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(cover(), .late)

        var event = RemoteEvent(.tabFrame)
        event.taskId = "task"
        event.tabId = "page"
        event.frame = 1
        event.image = Data([1])
        browser.receive(event)
        XCTAssertEqual(cover(), .none)
        XCTAssertEqual(cover(isConnected: false), .none, "the last picture stays while the host is away")
        XCTAssertFalse(browser.isPictureLate)
    }

    func testATabIsAskedForInItsOwnTask() {
        let task = UUID().uuidString, tab = UUID().uuidString
        let browser = browser([.init(tabId: tab, title: "One")], task: task)
        var asked: [RemoteRequest] = []
        browser.send = { request, _ in asked.append(request) }
        browser.selectSurfaceTab("browser:" + tab, taskID: task)
        XCTAssertEqual(browser.watchedSurface(in: task), "browser:" + tab)
        XCTAssertNil(browser.watchedSurface(in: UUID().uuidString))
        browser.selectSurfaceTab("files", taskID: task)
        XCTAssertEqual(asked.count, 1)
    }

    func testAFileOfAHostOpensInANewTabOnceItsFolderIsKnown() throws {
        let browser = RemoteBrowserModel()
        browser.canControlTabs = true
        var asked: [(request: RemoteRequest, answer: ((RemoteResponse) -> Void)?)] = [], refused = 0
        browser.send = { asked.append(($0, $1)) }
        func addresses() -> [String] {
            asked.compactMap { if case let .openTab("task", nil, address) = $0.request { address } else { nil } }
        }
        browser.openFile("/Users/dana/index.html", in: nil, taskID: "task") { _ in refused += 1 }
        XCTAssertEqual(addresses(), ["file:///Users/dana/index.html"])
        browser.hide()
        browser.follow("task")

        asked = []
        browser.openFile("site/index.html", in: nil, taskID: "task") { _ in refused += 1 }
        guard case .workspaceFiles("task")? = asked.first?.request else { return XCTFail("the folder is asked for first") }
        var folder = RemoteResponse(re: "folder")
        folder.workspaceRoot = "/Users/dana/app"
        asked[0].answer?(folder)
        XCTAssertEqual(addresses(), ["file:///Users/dana/app/site/index.html"])
        XCTAssertEqual(browser.taskID, "task")
        browser.hide()

        asked = []
        browser.openFile("site/index.html", in: nil, taskID: "task") { _ in refused += 1 }
        let late = asked.first?.answer
        browser.follow("another task")
        late?(folder)
        XCTAssertEqual(addresses(), [], "the person is at another task by now")
        XCTAssertEqual(refused, 0)

        asked = []
        browser.openFile("site/index.html", in: nil, taskID: "task") { _ in refused += 1 }
        asked.first?.answer?(.failure("folder", RemoteError(.unavailable)))
        XCTAssertEqual(refused, 1)
        XCTAssertNil(browser.taskID)
    }

    private func openedTabs(_ browser: RemoteBrowserModel, _ path: String, task: String) -> [String?] {
        var tabs: [String?] = []
        browser.send = { request, answer in
            guard case let .openTab(_, tabID, _) = request else { return }
            tabs.append(tabID)
            if tabID != nil { answer?(.failure("open", RemoteError(.notFound))) }
        }
        browser.openFile(path, in: nil, taskID: task) { _ in }
        return tabs
    }

    private func list(_ tabs: [RemoteBrowserTab], tab: String? = nil) -> RemoteResponse {
        var response = RemoteResponse(re: "list")
        response.tabs = tabs
        response.tabId = tab
        return response
    }

    func testAFileOfAHostThatIsOpenIsShownInItsTabAgain() {
        let task = UUID().uuidString, page = "file:///Users/dana/my%20site/index.html"
        func opened(_ tab: RemoteBrowserTab) -> [String?] {
            let browser = RemoteBrowserModel()
            browser.canControlTabs = true
            browser.send = { [self] _, answer in answer?(list([tab], tab: tab.tabId)) }
            browser.show(taskID: task)
            return openedTabs(browser, "/Users/dana/my site/index.html", task: task)
        }
        XCTAssertEqual(opened(.init(tabId: "one", url: page + "#top")), ["one", nil], "a tab that is gone gives way to a new one")
        XCTAssertEqual(opened(.init(tabId: "one", url: "file:///Users/dana/index.html")), [nil])
        XCTAssertEqual(opened(.init(tabId: "one", url: page, agentDriving: true)), [nil], "an agent's page stays as it is")
    }

    func testAFileOfAHostTakesATabOnlyFromAListThatIsUpToDate() {
        let task = UUID().uuidString, other = UUID().uuidString, path = "/Users/dana/index.html"
        let tab = RemoteBrowserTab(tabId: "one", url: "file://" + path)
        func followed() -> (browser: RemoteBrowserModel, answers: () -> Void) {
            let browser = self.browser([tab], task: task)
            browser.canControlTabs = true
            browser.listsTabs = true
            var waiting: [(RemoteResponse) -> Void] = []
            browser.send = { _, answer in if let answer { waiting.append(answer) } }
            browser.follow(task)
            return (browser, { [self] in
                let answers = waiting
                waiting = []
                for answer in answers { answer(list([tab], tab: tab.tabId)) }
            })
        }
        var (browser, answer) = followed()
        XCTAssertEqual(openedTabs(browser, path, task: task), [nil], "the list was asked for and hasn't come")

        (browser, answer) = followed()
        answer()
        XCTAssertEqual(openedTabs(browser, path, task: task), ["one", nil])

        (browser, answer) = followed()
        answer()
        browser.show(taskID: other)
        answer()
        XCTAssertEqual(openedTabs(browser, path, task: task), [nil], "another task's browser is watched")

        (browser, answer) = followed()
        answer()
        browser.rewatch()
        XCTAssertEqual(openedTabs(browser, path, task: task), [nil], "the connection is new")

        let old = self.browser([tab], task: task)
        old.canControlTabs = true
        old.follow(task)
        XCTAssertEqual(openedTabs(old, path, task: task), [nil], "the host doesn't list its tabs")
    }

    func testAHostsCopyNeedsThePersonsInputOnThatPageAMomentAgo() {
        let task = UUID().uuidString, tab = UUID().uuidString
        let browser = browser([.init(tabId: tab, title: "One")], task: task)
        browser.copiesFromPage = true
        browser.selectSurfaceTab("browser:" + tab, taskID: task)
        var copied: [String] = []
        browser.copyText = { copied.append($0) }
        func copy(_ text: String, tab: String, after pause: Duration = .zero) {
            var event = RemoteEvent(.tabCopied)
            event.taskId = task
            event.tabId = tab
            event.text = text
            browser.receive(event, at: .now + pause)
        }
        copy("unasked", tab: tab)
        browser.input(RemoteTabInput(kind: .mouse, x: 1, y: 1, button: "left", action: "move"))
        browser.scroll(x: 1, y: 1, deltaX: 0, deltaY: 10)
        copy("only looked at", tab: tab)
        browser.copy()
        copy("another tab", tab: UUID().uuidString)
        copy("late", tab: tab, after: .seconds(60))
        XCTAssertEqual(copied, [])
        copy("the selection", tab: tab)
        browser.input(.click(x: 1, y: 1))
        copy("the page's Copy button", tab: tab, after: .seconds(3))
        XCTAssertEqual(copied, ["the selection", "the page's Copy button"])
    }

    func testAPictureOfAnImpossibleSizeIsNotShown() {
        let task = UUID().uuidString, tab = UUID().uuidString
        let browser = browser([.init(tabId: tab, title: "One")], task: task)
        browser.selectSurfaceTab("browser:" + tab, taskID: task)
        func frame(_ number: Int, width: Double, height: Double) -> Int? {
            var event = RemoteEvent(.tabFrame)
            event.taskId = task
            event.tabId = tab
            event.frame = number
            event.image = Data([1])
            event.viewportWidth = width
            event.viewportHeight = height
            browser.receive(event)
            return browser.frame?.number
        }
        XCTAssertNil(frame(1, width: 1e300, height: 800))
        XCTAssertNil(frame(2, width: 1_280, height: .infinity))
        XCTAssertNil(frame(3, width: .nan, height: 800))
        XCTAssertNil(frame(4, width: -1, height: 800))
        XCTAssertEqual(frame(5, width: 1_280, height: 800), 5)
        XCTAssertEqual(frame(6, width: 1e300, height: 800), 5)
    }

    func testTheLastSyllableGoesBeforeTheKeyThatEndsIt() {
        var typing = TerminalTyping()
        typing.compose(at: 1, count: 1)
        XCTAssertEqual(typing.take(from: "가나"), "가")
        typing.endComposition()
        XCTAssertEqual(typing.take(from: "가나"), "나")
        XCTAssertEqual(typing.take(from: "가나"), "")
    }
}
