import Foundation
import SwiftTerm
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsRemoteTerminalTests: XCTestCase {
    func testAPairedDeviceGetsTheOutputInOrderAndTheExitLast() async throws {
        let fixture = Fixture()
        let viewer = Viewer()
        let refusal = await fixture.open("one", viewer: viewer, columns: 100, rows: 30)
        XCTAssertNil(refusal)
        let session = try XCTUnwrap(fixture.workspace.terminals.first)
        XCTAssertEqual(session.size, TerminalGrid(columns: 100, rows: 30))
        XCTAssertFalse(session.allowsClipboard)
        await Self.wait { session.isAtPrompt }

        XCTAssertNil(fixture.type("for /L %i in (1,1,400) do @echo line-%i-end\r", into: "one", with: viewer.permit))
        await Self.wait { await viewer.text.contains("line-400-end") }
        XCTAssertNil(fixture.type("exit 7\r", into: "one", with: viewer.permit))
        await Self.wait { await viewer.exit != nil }

        let updates = await viewer.updates
        guard case .resized(columns: 100, rows: 30)? = updates.first else { return XCTFail("The size comes first") }
        guard case .exited(7 << 8)? = updates.last else { return XCTFail("The exit comes last, as a wait status") }
        let text = await viewer.text
        var place = text.startIndex
        for line in 1...400 {
            guard let found = text.range(of: "line-\(line)-end", range: place..<text.endIndex) else {
                return XCTFail("line \(line) is missing or out of order")
            }
            place = found.upperBound
        }
        fixture.bridge.close(taskID: fixture.taskID, terminalID: "one")
        XCTAssertTrue(session.hasEnded)
        XCTAssertTrue(fixture.bridge.sessions.isEmpty)
    }

    func testAShellWaitsForAViewerThatFallsBehind() async throws {
        let fixture = Fixture()
        let viewer = Viewer(pausesAfter: 100_000)
        let refusal = await fixture.open("slow", viewer: viewer, columns: 120, rows: 30)
        XCTAssertNil(refusal)
        let session = try XCTUnwrap(fixture.workspace.terminals.first)
        await Self.wait { session.isAtPrompt }
        let filler = String(repeating: "x", count: 100)
        XCTAssertNil(fixture.type("for /L %i in (1,1,9000) do @echo %i-\(filler)\r", into: "slow", with: viewer.permit))
        await Self.wait { await viewer.isPaused }
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertFalse(session.bufferText.contains("9000-x"), "The shell runs on while its viewer has read nothing")
        XCTAssertTrue(session.isRunning)

        await viewer.resume()
        await Self.wait { await viewer.text.contains("9000-x") }
        let arrived = await viewer.text.contains("9000-x")
        XCTAssertTrue(arrived)
        session.end()
        XCTAssertFalse(viewer.permit.isValid)
        XCTAssertTrue(fixture.bridge.sessions.isEmpty)
    }

    func testAKeptShellIsDrawnAgainWhenItsDeviceComesBack() async throws {
        let fixture = Fixture()
        let first = Viewer()
        let refusal = await fixture.open("kept", viewer: first, columns: 90, rows: 20)
        XCTAssertNil(refusal)
        let session = try XCTUnwrap(fixture.workspace.terminals.first)
        await Self.wait { session.isAtPrompt }
        fixture.bridge.detach(taskID: fixture.taskID, terminalID: "kept", permit: first.permit) {}
        session.send("echo 한글 while-away\r")
        await Self.wait { session.bufferText.components(separatedBy: "while-away").count > 2 && session.isAtPrompt }
        let missed = await first.text
        XCTAssertFalse(missed.contains("while-away"))
        XCTAssertEqual(fixture.type("dir\r", into: "kept", with: first.permit)?.code, .notAllowed)

        let second = Viewer()
        let task = fixture.taskID
        XCTAssertEqual(fixture.bridge.attach(taskID: UUID().uuidString, terminalID: "kept", columns: 70, rows: 25,
                                             permit: second.permit, output: second.output)?.code, .notFound)
        XCTAssertNil(fixture.bridge.attach(taskID: task, terminalID: "kept", columns: 70, rows: 25, permit: second.permit,
                                           output: second.output))
        await Self.wait { await second.updates.count >= 2 }
        guard case .resized(columns: 70, rows: 25)? = await second.updates.first else { return XCTFail("The size comes first") }
        let screen = WindowsTerminalScreen(size: TerminalGrid(columns: 70, rows: 25))
        screen.terminal.feed(byteArray: Array(await second.bytes))
        XCTAssertTrue(screen.terminal.unwrappedText.contains("한글 while-away"), screen.terminal.unwrappedText)
        session.end()
    }

    func testOnlyTheDeviceThatHoldsAShellReachesIt() async throws {
        let fixture = Fixture()
        let viewer = Viewer(), other = Viewer()
        let refusal = await fixture.open("mine", viewer: viewer)
        XCTAssertNil(refusal)
        let task = fixture.taskID
        XCTAssertEqual(fixture.type("dir\r", into: "mine", with: other.permit)?.code, .notAllowed)
        XCTAssertEqual(fixture.bridge.resize(taskID: task, terminalID: "mine", columns: 40, rows: 10,
                                             permit: other.permit)?.code, .notAllowed)
        guard case let .success(status) = fixture.bridge.status(taskID: task, terminalID: "mine", permit: viewer.permit) else {
            return XCTFail("The holder reads the shell's state")
        }
        XCTAssertEqual(status.workspaceRoot, fixture.workspace.terminals.first?.workspaceURL.path(percentEncoded: false))
        viewer.permit.revoke()
        XCTAssertEqual(fixture.type("dir\r", into: "mine", with: viewer.permit)?.code, .notAllowed)
        let late = await fixture.open("late", viewer: viewer)
        XCTAssertEqual(late?.code, .notAllowed)
        XCTAssertEqual(fixture.workspace.terminals.count, 1)
        fixture.bridge.close(taskID: task, terminalID: "mine")
    }

    func testAShellOnASlowDriveOpensForAPairedDevice() async throws {
        let fixture = Fixture(isQuick: false)
        let viewer = Viewer()
        let refusal = await fixture.open("away", viewer: viewer, columns: 100, rows: 30)
        XCTAssertNil(refusal)
        let session = try XCTUnwrap(fixture.workspace.terminals.first)
        XCTAssertTrue(session.isRunning)
        await Self.wait { session.isAtPrompt }
        XCTAssertNil(fixture.type("exit 7\r", into: "away", with: viewer.permit))
        await Self.wait { await viewer.exit != nil }
        guard case .resized(columns: 100, rows: 30)? = await viewer.updates.first else { return XCTFail("The size comes first") }
        fixture.bridge.close(taskID: fixture.taskID, terminalID: "away")
    }

    func testAShellClosedOrForbiddenWhileItStartsIsRefused() async throws {
        for closes in [true, false] {
            let fixture = Fixture(isQuick: false)
            let viewer = Viewer()
            let opening = Task { await fixture.open("away", viewer: viewer) }
            while fixture.workspace.terminals.isEmpty { await Task.yield() }
            let session = try XCTUnwrap(fixture.workspace.terminals.first)
            XCTAssertTrue(session.isStarting)
            if closes {
                fixture.bridge.close(taskID: fixture.taskID, terminalID: "away")
            } else {
                viewer.permit.revoke()
            }
            let refusal = await opening.value
            XCTAssertEqual(refusal?.code, closes ? .unavailable : .notAllowed)
            XCTAssertTrue(session.hasEnded)
            XCTAssertFalse(session.isRunning)
            XCTAssertTrue(fixture.bridge.sessions.isEmpty)
        }
    }

    func testAShellHasTheSizeOfTheViewerUsedLast() {
        let session = Fixture.session()
        var sizes: [TerminalGrid] = []
        session.onResize = { sizes.append($0) }
        session.resize(columns: 120, rows: 20)
        session.request(.remote("a"), columns: 60, rows: 40)
        XCTAssertEqual(session.size, TerminalGrid(columns: 120, rows: 20))
        session.use(.remote("a"))
        XCTAssertEqual(session.size, TerminalGrid(columns: 60, rows: 40))
        session.resize(columns: 110, rows: 22)
        XCTAssertEqual(session.size, TerminalGrid(columns: 60, rows: 40))
        session.type([])
        XCTAssertEqual(session.size, TerminalGrid(columns: 110, rows: 22))
        session.use(.remote("a"))
        session.removeViewer(.remote("a"))
        XCTAssertEqual(session.size, TerminalGrid(columns: 110, rows: 22))
        XCTAssertEqual(sizes.map(\.columns), [120, 60, 110, 60, 110])
        XCTAssertEqual(TerminalGrid.allowed(columns: 1, rows: 900), TerminalGrid(columns: 2, rows: 300))
    }

    func testALongTerminalTakesTheLastSizeOfADrag() async {
        let session = Fixture.session(), view = NSObject(), viewer = TerminalViewer.view(ObjectIdentifier(view))
        var sizes: [Int] = []
        session.onResize = { sizes.append($0.columns) }
        session.show(on: view, .init(changed: {}, copy: { _ in }))
        for columns in [100, 101, 102] { session.requestSoon(viewer, columns: columns, rows: 20) }
        XCTAssertEqual(sizes, [100, 101, 102], "A short one follows every step")

        session.screen.terminal.feed(text: String(repeating: "line\r\n", count: 1_500))
        for columns in 103...140 { session.requestSoon(viewer, columns: columns, rows: 20) }
        XCTAssertLessThan(sizes.count, 41)
        await Self.wait(5) { session.size.columns == 140 }
        XCTAssertEqual(session.screen.terminal.cols, 140)
        XCTAssertEqual(sizes.last, 140)

        for columns in 141...150 { session.requestSoon(viewer, columns: columns, rows: 20) }
        session.type([], from: viewer)
        XCTAssertEqual(sizes.last, 150, "What is typed finds the size on screen")
        for columns in 151...160 { session.requestSoon(viewer, columns: columns, rows: 20) }
        session.hide(from: view)
        XCTAssertEqual(sizes.last, 160, "A closed panel leaves its last size")
    }

    func testOnlyALongTerminalWaitsBetweenTwoSizes() {
        let start = ContinuousClock.now, long = TerminalSizePace.longScrollback + 1
        var pace = TerminalSizePace()
        XCTAssertFalse(pace.waits(from: 80, to: 90, scrollback: long, now: start))
        pace.changed(at: start)
        XCTAssertTrue(pace.waits(from: 90, to: 91, scrollback: long, now: start + .milliseconds(20)))
        XCTAssertFalse(pace.waits(from: 90, to: 90, scrollback: long, now: start + .milliseconds(20)))
        XCTAssertFalse(pace.waits(from: 90, to: 91, scrollback: 10, now: start + .milliseconds(20)))
        XCTAssertFalse(pace.waits(from: 90, to: 91, scrollback: long, now: start + TerminalSizePace.pause))
    }

    func testEachViewHasASizeOfItsOwn() async {
        let session = Fixture.session(), first = NSObject(), second = NSObject()
        let one = TerminalViewer.view(ObjectIdentifier(first)), two = TerminalViewer.view(ObjectIdentifier(second))
        for view in [first, second] { session.show(on: view, .init(changed: {}, copy: { _ in })) }
        session.request(one, columns: 120, rows: 30)
        session.request(two, columns: 70, rows: 20)
        XCTAssertEqual(session.size.columns, 120)
        session.bringForward(two)
        XCTAssertEqual(session.size.columns, 70)
        session.type([], from: one)
        session.request(two, columns: 72, rows: 20)
        session.bringForward(two)
        XCTAssertEqual(session.size.columns, 120)
        session.request(.remote("a"), columns: 40, rows: 40)
        session.use(.remote("a"))
        session.bringForward(one)
        XCTAssertEqual(session.size.columns, 40)
        session.removeViewer(.remote("a"))
        XCTAssertEqual(session.size.columns, 120)
        session.hide(from: first)
        await Self.wait(5) { session.size.columns == 72 }
        XCTAssertEqual(session.size, TerminalGrid(columns: 72, rows: 20))
        XCTAssertTrue(session.hasVisiblePanel)
    }

    func testATallerShellKeepsItsCursorInView() {
        XCTAssertEqual(TerminalGridView.firstShownRow(cursor: 20, of: 24, visible: 24), 0)
        XCTAssertEqual(TerminalGridView.firstShownRow(cursor: 3, of: 40, visible: 24), 0)
        XCTAssertEqual(TerminalGridView.firstShownRow(cursor: 30, of: 40, visible: 24), 7)
        XCTAssertEqual(TerminalGridView.firstShownRow(cursor: 39, of: 40, visible: 24), 16)
        XCTAssertEqual(TerminalGridView.firstShownRow(cursor: 5, of: 10, visible: 24), 0)
    }

    func testARemoteShellsLinksStayWithPagesFilesAndTasks() throws {
        let session = Fixture.session()
        let program = try XCTUnwrap(URL(string: "ms-settings:display"))
        let page = try XCTUnwrap(URL(string: "https://example.com/a"))
        XCTAssertTrue(session.opens(program))
        session.markRemoteOrigin()
        XCTAssertFalse(session.opens(program))
        XCTAssertTrue(session.opens(page))
        let file = try XCTUnwrap(URL(string: "file:///C:/work/a.txt"))
        XCTAssertTrue(session.leads(to: page))
        XCTAssertFalse(session.leads(to: file))
        session.onOpenLink = { _ in }
        XCTAssertTrue(session.leads(to: file))
        XCTAssertFalse(session.leads(to: program))
    }

    func testAnExitCodeReadsAsAWaitStatus() {
        XCTAssertEqual(NativeTerminalSession.waitStatus(ofExit: 0), 0)
        XCTAssertEqual(NativeTerminalSession.waitStatus(ofExit: 7), 7 << 8)
        XCTAssertEqual(NativeTerminalSession.waitStatus(ofExit: 256), 1 << 8)
        XCTAssertEqual(NativeTerminalSession.waitStatus(ofExit: Int32(bitPattern: 0xC000_013A)), 0x3A << 8)
    }

    private static func wait(_ seconds: Int = 60, _ isTrue: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !(await isTrue()), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

@MainActor
private final class Fixture {
    static let launch = ShellLaunchEnvironment(
        executable: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#,
        arguments: ["/d", "/k", "prompt $P$G"])

    let bridge = RemoteTerminalBridge()
    let workspace = TaskWorkspaceState()
    let task = SessionRecord(harness: .claudeCode, workspaceURL: FileManager.default.temporaryDirectory,
                             runtimeExecutableURL: URL(filePath: #"C:\none\claude.exe"#), title: "Terminal")

    init(isQuick: Bool = true) {
        bridge.launch = Self.launch
        guard !isQuick else { return }
        workspace.terminalFactory = { folder, launch, taskID in
            NativeTerminalSession(workspaceURL: folder, launch: launch, taskID: taskID, isQuick: { _ in false })
        }
    }

    var taskID: String { task.id.uuidString }

    static func session() -> NativeTerminalSession {
        NativeTerminalSession(workspaceURL: FileManager.default.temporaryDirectory, launch: launch)
    }

    func open(_ id: String, viewer: Viewer, columns: Int = 80, rows: Int = 24) async -> RemoteError? {
        await bridge.open(in: workspace, task: task, terminalID: id, columns: columns, rows: rows, permit: viewer.permit,
                          output: viewer.output)
    }

    func type(_ text: String, into id: String, with permit: RemoteTerminalPermit) -> RemoteError? {
        bridge.input(taskID: taskID, terminalID: id, data: Data(text.utf8), permit: permit)
    }
}

private actor Viewer {
    nonisolated let permit = RemoteTerminalPermit()
    private(set) var updates: [RemoteTerminalUpdate] = []
    private(set) var bytes = Data()
    private(set) var exit: Int32?
    private(set) var isPaused = false
    private var pausesAfter: Int
    private var waiting: CheckedContinuation<Void, Never>?

    init(pausesAfter: Int = .max) { self.pausesAfter = pausesAfter }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    nonisolated var output: @Sendable (RemoteTerminalUpdate) async -> Void { { [self] in await accept($0) } }

    func resume() {
        pausesAfter = .max
        waiting?.resume()
        waiting = nil
    }

    private func accept(_ update: RemoteTerminalUpdate) async {
        updates.append(update)
        switch update {
        case let .output(data):
            bytes += data
            guard bytes.count >= pausesAfter else { return }
            isPaused = true
            await withCheckedContinuation { waiting = $0 }
        case .resized: break
        case let .exited(status): exit = status
        }
    }
}

@MainActor
final class WindowsHostTerminalTests: XCTestCase {
    func testAHostsShellDrawsItsOutputAndGetsTheTyping() {
        let host = FakeHost()
        let session = NativeTerminalSession(workspaceURL: RemoteTerminalModel.placeholderFolder(for: "task 1"),
                                            launch: Fixture.launch, hosting: host)
        session.markRemoteOrigin()
        session.resize(columns: 90, rows: 20)
        XCTAssertEqual(host.size, TerminalGrid(columns: 90, rows: 20))
        session.type(Array("early".utf8))
        XCTAssertTrue(host.sent.isEmpty, "Typing waits for the host's shell")

        session.start()
        XCTAssertTrue(session.hasShell)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.statusText, "Connecting…")
        host.statusMessage = nil
        host.onReady?()
        XCTAssertTrue(session.isRunning)
        XCTAssertTrue(session.foregroundIsUnknown)
        XCTAssertFalse(session.isAtPrompt)
        host.isAtPrompt = true
        XCTAssertTrue(session.isAtPrompt)

        host.onOutput?(Array("한글 from the host\r\n$ ".utf8)[...])
        XCTAssertFalse(session.takesKeyRecords, "The host's shell may be a Mac's")
        host.onOutput?(Array("\u{1B}[?90".utf8)[...])
        host.onOutput?(Array("01h".utf8)[...])
        XCTAssertTrue(session.takesKeyRecords)
        XCTAssertEqual(session.screenRepaint?.suffix(8), Data("\u{1B}[?9001h".utf8))
        XCTAssertTrue(session.bufferText.contains("한글 from the host"))
        session.type(Array("ls\r".utf8))
        XCTAssertEqual(host.sent, "ls\r")
        session.end()
        XCTAssertTrue(host.isStopped)
    }

    func testOnlyTheHostAnswersItsProgramsQuestions() {
        let host = FakeHost()
        let session = NativeTerminalSession(workspaceURL: URL(filePath: #"C:\work"#), launch: Fixture.launch, hosting: host)
        session.start()
        host.onReady?()
        host.onOutput?(Array("\u{1B}[6n\u{1B}[c".utf8)[...])
        XCTAssertEqual(host.sent, "", "A second answer would arrive as typing")
        host.onOutput?(Array("\u{1B}[?1000h\u{1B}[?1006h".utf8)[...])
        session.point { $0.sendEvent(buttonFlags: 0, x: 4, y: 2) }
        XCTAssertEqual(host.sent, "\u{1B}[<0;5;3M")
        session.end()
    }

    func testAHostsShellEndsWithItsExitCodeOrSignal() {
        for (status, code, signal) in [(7 << 8, 7, nil), (9, nil, 9), (nil, nil, nil)] as [(Int32?, Int32?, Int32?)] {
            let host = FakeHost()
            let session = NativeTerminalSession(workspaceURL: URL(filePath: #"C:\work"#), launch: Fixture.launch, hosting: host)
            session.start()
            host.statusMessage = nil
            host.onReady?()
            host.onExit?(status)
            XCTAssertFalse(session.isRunning)
            XCTAssertEqual(session.exitCode, code)
            XCTAssertEqual(session.terminationSignal, signal)
            session.end()
        }
    }

    func testATerminalWithoutAConnectionSaysSo() {
        let stream = RemoteTerminalStream(owner: nil, taskID: "task")
        let session = NativeTerminalSession(workspaceURL: RemoteTerminalModel.placeholderFolder(for: "task"),
                                            launch: Fixture.launch, hosting: RemoteTerminalHosting(stream: stream))
        XCTAssertEqual(TerminalTabTitle.defaultTitle(of: session), L10n.string("Terminal"))
        session.start()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hostStatus, L10n.string("The remote terminal is unavailable."))
        session.end()
    }

    func testEveryTaskOfAHostKeepsItsOwnTerminals() {
        let terminals = RemoteTerminalModel()
        var opened: [String] = []
        let first = terminals.workspace(for: "one") { opened.append($0.absoluteString) }
        XCTAssertTrue(terminals.workspace(for: "one") === first)
        XCTAssertFalse(terminals.workspace(for: "two") === first)
        let folder = RemoteTerminalModel.placeholderFolder(for: "one")
        let session = terminals.workspace(for: "one") { opened.append("again " + $0.absoluteString) }
            .terminal(in: folder, launch: Fixture.launch, taskID: nil)
        XCTAssertNotNil(session.hosting)
        XCTAssertFalse(session.allowsClipboard)
        session.open(URL(string: "https://example.com/")!) { _ in XCTFail("The task's window opens it") }
        XCTAssertEqual(opened, ["again https://example.com/"])
        session.open(URL(string: "ms-settings:display")!) { _ in XCTFail("Not another program's address") }
        XCTAssertEqual(session.actionError, L10n.string("This link is not supported in a remote terminal."))
        XCTAssertEqual(opened.count, 1)
        terminals.close()
        XCTAssertTrue(terminals.workspaces.isEmpty)
        XCTAssertTrue(session.hasEnded)
    }

    func testTheHostPanelsTerminalFollowsItsOwnLayout() {
        let panel = TaskWorkspaceState(), terminals = TaskWorkspaceState()
        let target = TaskTerminalPanel.Target(id: UUID(), folder: RemoteTerminalModel.placeholderFolder(for: "one"),
                                              additionalFolders: [], hostTaskID: "one")
        let places = TaskTerminalPanel.Places(layout: { _ in panel }, terminals: { _ in terminals })
        XCTAssertTrue(places.layout(target) === panel)
        XCTAssertTrue(places.terminals(target) === terminals)
        XCTAssertNil(target.taskID, "A host's task isn't one of this PC's")
        XCTAssertTrue(target.contains(URL(filePath: "/Users/someone/project")))
    }
}

final class WindowsRemoteCheckTests: XCTestCase {
    func testTheHostOfACheckNeedsTheBackgroundTestModeAndItsOwnIdentity() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "check-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let identity = RemoteIdentity.generate()
        try identity.stored.write(to: file)
        let environment = ["YARDLET_REMOTE_QA_IDENTITY": file.nativePath, "YARDLET_REMOTE_QA_PORT": "47999"]
        XCTAssertNil(WindowsRemoteCheck(environment, isInBackground: false))
        XCTAssertNil(WindowsRemoteCheck(environment.filter { $0.key != "YARDLET_REMOTE_QA_PORT" }, isInBackground: true))
        let check = try XCTUnwrap(WindowsRemoteCheck(environment, isInBackground: true))
        XCTAssertEqual(try check.identity.load(), identity)
        XCTAssertThrowsError(try check.identity.save(.generate()))
        XCTAssertNil(check.platform.builtInRelay())
        XCTAssertTrue(check.platform.interfaces().isEmpty)
    }
}

@MainActor
private final class FakeHost: TerminalHosting {
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    var onExit: ((Int32?) -> Void)?
    var onReady: (() -> Void)?
    var isReady = false
    var statusMessage: String? = "Connecting…"
    var isAtPrompt: Bool?
    private(set) var sent = ""
    private(set) var size: TerminalGrid?
    private(set) var isStopped = false
    var processID: Int32? { nil }
    var foregroundProcessGroup: Int32? { nil }
    var workspaceURL: URL? { nil }

    func refreshPromptState() async -> Bool? { isAtPrompt }
    func start() {}
    func send(_ bytes: ArraySlice<UInt8>) { sent += String(decoding: bytes, as: UTF8.self) }
    func resize(columns: Int, rows: Int) { size = TerminalGrid(columns: columns, rows: rows) }
    func stop() { isStopped = true }
}
