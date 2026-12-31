import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCodexSandboxTests: XCTestCase {
    private var folder = URL(filePath: "C:/")
    private var preferences: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "sandbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        preferences = WindowsPreferences.open(in: folder, movingFrom: UserDefaults(suiteName: "empty-\(UUID().uuidString)")!)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ config: String) throws {
        try Data(config.utf8).write(to: folder.appending(path: "config.toml"))
    }

    func testReadsWhetherASandboxWasChosen() throws {
        XCTAssertNil(CodexSandboxChoice.read(home: folder).mode)
        let configs: [(String, CodexSandboxMode?)] = [
            ("[windows]\nsandbox = \"elevated\"\n", .elevated), ("model = \"x\"\r\n[windows]\r\nsandbox = 'unelevated'\r\n", .unelevated),
            ("windows.sandbox = \"elevated\"\n", .elevated), ("[windows]\nsandbox = \"none\"\n", nil),
            ("[windows]\nsandbox_private_desktop = true\n", nil), ("sandbox_mode = \"workspace-write\"\n", nil)
        ]
        for (config, mode) in configs {
            try write(config)
            XCTAssertEqual(CodexSandboxChoice.read(home: folder).mode, mode, config)
        }
    }

    func testOnlyBoundedPermissionsNeedTheSandbox() {
        XCTAssertEqual(CodexRunLocation.allCases.filter(\.needsSandbox), [.askForApproval, .approveForMe, .readOnly])
    }

    func testAsksOnceUntilTheSettingsChange() async throws {
        let codex = SandboxCodex(readiness: "notConfigured")
        let setup = CodexSandboxSetup(preferences: preferences) {}
        await setup.look(at: place(codex))
        XCTAssertEqual(setup.phase(of: folder), .missing)
        await setup.look(at: place(codex))
        let asked = await codex.methods
        XCTAssertEqual(asked, ["initialize", "windowsSandbox/readiness"])

        try write("[windows]\nsandbox = \"unelevated\"\n")
        await setup.look(at: place(codex))
        XCTAssertNil(setup.phase(of: folder))
        let after = await codex.methods
        XCTAssertEqual(after, asked, "The way without an administrator needs nothing more")
    }

    func testAChosenSandboxWhoseSetupIsGoneIsTold() async throws {
        try write("[windows]\nsandbox = \"elevated\"\n")
        let setup = CodexSandboxSetup(preferences: preferences) {}
        await setup.look(at: place(SandboxCodex(readiness: "updateRequired")))
        XCTAssertEqual(setup.phase(of: folder), .outdated)
        XCTAssertEqual(CodexSandboxSetup.Phase.outdated.offers, [.elevated, .unelevated])
        let other = CodexSandboxSetup(preferences: preferences) {}
        await other.look(at: place(SandboxCodex(readiness: "ready")))
        XCTAssertNil(other.phase(of: folder))
    }

    func testAnOlderCodexIsAskedOnceAndLeftAlone() async {
        let codex = SandboxCodex(readiness: nil)
        let setup = CodexSandboxSetup(preferences: preferences) {}
        for _ in 0..<2 { await setup.look(at: place(codex)) }
        XCTAssertNil(setup.phase(of: folder))
        let methods = await codex.methods
        XCTAssertEqual(methods, ["initialize", "windowsSandbox/readiness"])
    }

    func testACodexThatCouldNotBeAskedIsAskedAgain() async {
        let setup = CodexSandboxSetup(preferences: preferences) {}
        await setup.look(at: place(SandboxCodex(readiness: "notConfigured", starts: false)))
        XCTAssertNil(setup.phase(of: folder))
        await setup.look(at: place(SandboxCodex(readiness: "notConfigured")))
        XCTAssertEqual(setup.phase(of: folder), .missing)
    }

    func testSetsUpAndTellsTheTasks() async {
        let codex = SandboxCodex(readiness: "notConfigured", completes: ["mode": .string("elevated"), "success": .bool(true)])
        var told = 0
        let setup = CodexSandboxSetup(preferences: preferences) { told += 1 }
        await setup.look(at: place(codex))
        await setup.setUp(.elevated, at: place(codex, folder: URL(filePath: "C:/made/up")))
        XCTAssertEqual(setup.phase(of: folder), .ready)
        XCTAssertEqual(told, 1)
        let started = await codex.setups
        XCTAssertEqual(started, [.object(["mode": .string("elevated"), "cwd": .string("C:\\made\\up")])])
        setup.dismiss(folder)
        XCTAssertNil(setup.phase(of: folder))
    }

    func testAFolderOnAShareIsNotNamed() {
        let share = CodexProtocol.windowsSandboxSetup(id: 1, mode: .unelevated, folder: URL(filePath: "//server/share/work"))
        XCTAssertEqual(share.params, .object(["mode": .string("unelevated")]))
    }

    func testTellsWhyItFailed() async {
        for (error, words) in [("The operation was canceled by the user. (os error 1223)", L10n.string("Windows was not given permission.")),
                               ("access is denied", "access is denied")] {
            let codex = SandboxCodex(readiness: "notConfigured",
                                     completes: ["mode": .string("elevated"), "success": .bool(false), "error": .string(error)])
            var told = 0
            let setup = CodexSandboxSetup(preferences: preferences) { told += 1 }
            await setup.setUp(.elevated, at: place(codex))
            XCTAssertEqual(setup.phase(of: folder), .failed(.elevated, words))
            XCTAssertEqual(told, 0)
        }
    }

    func testAFailureStaysWhileTheTaskIsLookedAtAgain() async {
        let setup = CodexSandboxSetup(preferences: preferences) {}
        let refused = SandboxCodex(readiness: "notConfigured", completes: ["success": .bool(false), "error": .string("no room")])
        await setup.setUp(.elevated, at: place(refused))
        await setup.look(at: place(refused))
        XCTAssertEqual(setup.phase(of: folder), .failed(.elevated, "no room"), "Windows' own question takes the window's place and gives it back")
        try? write("[windows]\nsandbox = \"elevated\"\n")
        await setup.look(at: place(SandboxCodex(readiness: "ready")))
        XCTAssertNil(setup.phase(of: folder))
    }

    func testAProgramThatEndsOrNeverAnswersIsAFailure() async {
        let ends = SandboxCodex(readiness: "notConfigured", endsInSetup: true)
        let first = await CodexSandboxClient { ends }.setUp(.unelevated, folder: nil)
        XCTAssertEqual(first, .failed(nil))
        let silent = SandboxCodex(readiness: "notConfigured")
        let second = await CodexSandboxClient { silent }.setUp(.unelevated, folder: nil, limit: .milliseconds(50))
        XCTAssertEqual(second, .failed(nil))
        let isStopped = await silent.isStopped
        XCTAssertTrue(isStopped)
    }

    func testNotNowIsKept() async {
        let setup = CodexSandboxSetup(preferences: preferences) {}
        let codex = SandboxCodex(readiness: "notConfigured", completes: ["success": .bool(false)])
        await setup.setUp(.elevated, at: place(codex))
        XCTAssertEqual(setup.phase(of: folder), .failed(.elevated, nil))
        XCTAssertFalse(setup.isPutAside(folder))
        setup.putAside(folder)
        XCTAssertNil(setup.phase(of: folder))
        await setup.look(at: place(codex))
        XCTAssertEqual(setup.phase(of: folder), .missing, "The settings go on offering it")
        let next = CodexSandboxSetup(preferences: preferences) {}
        XCTAssertTrue(next.isPutAside(folder))
        XCTAssertFalse(next.isPutAside(folder.appending(path: "another account")))
    }

    func testTheOfferedWaysAndTheirWords() {
        XCTAssertEqual(CodexSandboxSetup.Phase.missing.offers, [.elevated, .unelevated])
        XCTAssertEqual(CodexSandboxSetup.Phase.settingUp(.elevated).offers, [])
        XCTAssertEqual(CodexSandboxMode.elevated.title(after: .missing), L10n.string("Set Up"))
        XCTAssertEqual(CodexSandboxMode.elevated.title(after: .failed(.elevated, nil)), L10n.string("Try Again"))
        XCTAssertEqual(CodexSandboxMode.unelevated.title(after: .failed(.elevated, nil)), L10n.string("Set Up Without Administrator"))
    }

    private func place(_ codex: SandboxCodex, folder work: URL? = nil) -> CodexSandboxSetup.Place {
        CodexSandboxSetup.Place(home: folder, client: CodexSandboxClient { codex }, folder: work)
    }
}

private actor SandboxCodex: CodexTransport {
    private let readiness: String?
    private let completes: [String: JSONValue]?
    private let endsInSetup: Bool
    private let starts: Bool
    private var stream = AsyncStream<CodexRawFrame>.makeStream()
    private(set) var methods: [String] = []
    private(set) var setups: [JSONValue] = []
    private(set) var isStopped = false

    init(readiness: String?, completes: [String: JSONValue]? = nil, endsInSetup: Bool = false, starts: Bool = true) {
        self.readiness = readiness
        self.completes = completes
        self.endsInSetup = endsInSetup
        self.starts = starts
    }

    func start() async throws {
        if !starts { throw CancellationError() }
        stream = AsyncStream<CodexRawFrame>.makeStream()
    }

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        methods.append(request.method)
        switch request.method {
        case "windowsSandbox/readiness":
            guard let readiness else {
                throw CodexRPCRequestFailure(requestID: 2, payload: .object(["code": .integer(-32600), "message": .string("unknown")]))
            }
            return answer(["status": .string(readiness)])
        case "windowsSandbox/setupStart":
            setups.append(request.params)
            if let completes { yield("windowsSandbox/setupCompleted", completes) }
            if endsInSetup { stream.continuation.finish() }
            return answer(["started": .bool(true)])
        default:
            return answer([:])
        }
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}
    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}
    func notifications() async -> AsyncStream<CodexRawFrame> { stream.stream }

    func stop() async {
        isStopped = true
        stream.continuation.finish()
    }

    private func answer(_ result: [String: JSONValue]) -> CodexRPCIncomingMessage {
        CodexRPCIncomingMessage(id: .integer(2), method: nil, params: nil, result: .object(result), error: nil, emittedAtMs: nil)
    }

    private func yield(_ method: String, _ params: [String: JSONValue]) {
        let message = CodexRPCIncomingMessage(id: nil, method: method, params: .object(params), result: nil, error: nil, emittedAtMs: nil)
        stream.continuation.yield(CodexRawFrame(message: message, data: Data()))
    }
}
