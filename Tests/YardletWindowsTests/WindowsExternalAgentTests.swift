import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class WindowsExternalAgentTests: XCTestCase {
    private final class Host: ExternalAgentHosting {
        var calls: [String] = []

        func externalAgentApprovalCard(tool: String, arguments: ToolJSON, client: String,
                                       callerID: Foundation.UUID) async -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal> {
            .success(ExternalAgentApprovalCard(target: "Project: Yardlet", preview: arguments["prompt"]?.stringValue ?? ""))
        }

        func callExternalAgentTool(named name: String, arguments: ToolJSON, client: String,
                                   callerID: Foundation.UUID) async -> AgentToolResult {
            calls.append("\(client) \(name)")
            return .text("done")
        }

        func externalAgentApprovalsChanged(added: ExternalAgentApproval?, removed: [Foundation.UUID],
                                           isPending: @escaping @MainActor (Foundation.UUID) -> Bool) {}
    }

    private var root: URL!
    private var folder: URL { root.appending(path: "external-agents", directoryHint: .isDirectory) }
    private var folderPath: String { WindowsPrivateFolder.native(folder.path(percentEncoded: false)) }
    private var tokenPath: String { folderPath + #"\token"# }
    private var pipePath: String { folderPath + #"\bridge.pipe"# }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "Yardlet-test-\(Foundation.UUID().uuidString)",
                                                                directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func bridge(_ host: Host, defaults: UserDefaults? = nil) -> ExternalAgentBridge {
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: folder, defaults: defaults ?? UserDefaults(suiteName: "WindowsExternalAgentTests-\(Foundation.UUID().uuidString)")!,
            helperPath: #"C:\Users\Some One\YardletApp\current\yardlet-mcp.exe"#,
            listen: { try WindowsExternalAgentListener(nameFile: $0, handler: $1) }))
        bridge.host = host
        return bridge
    }

    private func invoker(_ client: String = "Hermes") -> ExternalAgentToolInvoker {
        ExternalAgentToolInvoker(client: client, environment: [ExternalAgentToolCatalog.directoryVariable: folderPath])
    }

    private func token() throws -> String {
        try String(contentsOfFile: tokenPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func giveToThisUser(_ path: String) throws {
        let user = try XCTUnwrap(WindowsNamedPipe.currentUserSID())
        var descriptor: PSECURITY_DESCRIPTOR?
        XCTAssertTrue("O:\(user)".withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
        })
        defer { LocalFree(descriptor) }
        _ = path.withCString(encodedAs: UTF16.self) {
            SetFileSecurityW($0, DWORD(OWNER_SECURITY_INFORMATION), descriptor)
        }
    }

    func testAnOutsideAgentReachesTheBridgeWithItsTokenOnly() async throws {
        let host = Host()
        let bridge = bridge(host)
        let agent = invoker()
        let whileOff = await agent.call(tool: SessionToolCatalog.listTasks, arguments: .object([:]))
        XCTAssertEqual(whileOff, ExternalAgentToolCatalog.bridgeOff)

        bridge.setOn(true)
        XCTAssertNil(bridge.problem)
        let listed = await agent.listTools()
        XCTAssertEqual(listed?.tools.count, ExternalAgentToolCatalog.tools.count)
        let answered = await agent.call(tool: SessionToolCatalog.listTasks, arguments: .object([:]))
        XCTAssertFalse(answered.isError, "\(answered)")
        XCTAssertEqual(host.calls, ["Hermes list_tasks"])

        let stranger = ExternalAgentToolInvoker(client: "Hermes", environment: [
            ExternalAgentToolCatalog.directoryVariable: folderPath,
            ExternalAgentToolCatalog.tokenVariable: String(repeating: "0", count: 64)
        ])
        let refused = await stranger.call(tool: SessionToolCatalog.listTasks, arguments: .object([:]))
        XCTAssertEqual(refused, ExternalAgentBridge.unrecognizedToken)
        XCTAssertEqual(host.calls.count, 1)

        bridge.setOn(false)
        let afterwards = await agent.call(tool: SessionToolCatalog.listTasks, arguments: .object([:]))
        XCTAssertEqual(afterwards, ExternalAgentToolCatalog.bridgeOff)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderPath))
    }

    func testTurningOffForgetsWhyItCouldNotStart() {
        struct Refused: Error {}
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: folder, defaults: UserDefaults(suiteName: "WindowsExternalAgentTests-\(Foundation.UUID().uuidString)")!,
            listen: { _, _ in throw Refused() }))
        bridge.setOn(true)
        XCTAssertNotNil(bridge.problem)
        bridge.setOn(false)
        XCTAssertNil(bridge.problem)
    }

    func testTheFolderAndItsFilesNameTheUserAlone() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try giveToThisUser(folderPath)
        XCTAssertFalse(WindowsPrivateFolder.isPrivate(folderPath), "A folder made the usual way takes its parent's list")
        let bridge = bridge(Host())
        bridge.setOn(true)
        defer { bridge.setOn(false) }
        XCTAssertNil(bridge.problem)
        for path in [folderPath, tokenPath, pipePath] {
            XCTAssertTrue(WindowsPrivateFolder.isPrivate(path), path)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folderPath).sorted(), ["bridge.pipe", "token"])
    }

    func testTheTokenStaysForTheNextLaunchUnlessItWasOpenToOthers() throws {
        let defaults = UserDefaults(suiteName: "WindowsExternalAgentTests-\(Foundation.UUID().uuidString)")!
        let first = bridge(Host(), defaults: defaults)
        first.setOn(true)
        let kept = try token()
        first.shutDown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pipePath))

        let second = bridge(Host(), defaults: defaults)
        second.start()
        XCTAssertEqual(try token(), kept)
        second.shutDown()

        let copy = root.appending(path: "copy")
        try Data((kept + "\n").utf8).write(to: copy)
        try FileManager.default.removeItem(atPath: tokenPath)
        try FileManager.default.moveItem(atPath: WindowsPrivateFolder.native(copy.path(percentEncoded: false)), toPath: tokenPath)
        XCTAssertFalse(WindowsPrivateFolder.isPrivate(tokenPath))
        let third = bridge(Host(), defaults: defaults)
        third.start()
        XCTAssertNotEqual(try token(), kept)
        third.setOn(false)
    }

    func testAJunctionInPlaceOfTheFolderIsRefused() throws {
        let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(filePath: #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/c", "mklink", "/J", folderPath, WindowsPrivateFolder.native(elsewhere.path(percentEncoded: false))]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try XCTSkipIf(process.terminationStatus != 0, "No junction could be made here")

        let bridge = bridge(Host())
        bridge.setOn(true)
        XCTAssertNotNil(bridge.problem)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.nativePath), [])
        bridge.setOn(false)
    }

    func testThePipeOfAnotherAccountIsLeftBeforeAnythingIsSent() throws {
        let system = #"\\.\pipe\wkssvc"#
        guard let pipe = try? WindowsNamedPipe.connect(path: system, timeout: 2) else {
            throw XCTSkip("The workstation service has no pipe here")
        }
        defer { pipe.close() }
        XCTAssertFalse(WindowsPrivateFolder.isOwnedByThisUser(pipe.handle))
        XCTAssertThrowsError(try WindowsNamedPipe.exchange(path: system, request: Data("x".utf8), timeout: 2,
                                                           maximumReplyLength: 64, isOwn: true)) { error in
            XCTAssertEqual(error as? UnixSocketError, .unexpectedPeer(system))
        }
        for name in [system, #"\\server\pipe\Yardlet-agents-1-A"#, #"\\.\pipe\Yardlet-agents-1-A\x"#] {
            let file = root.appending(path: "bridge.pipe")
            try Data(name.utf8).write(to: file)
            XCTAssertNil(WindowsExternalAgentPipe.endpoint(in: file.path(percentEncoded: false)), name)
        }
    }

    func testAnAgentThatLeavesOrSpeaksAgainWithdrawsItsCard() async throws {
        for speaks in [false, true] {
            let host = Host()
            let bridge = bridge(host)
            bridge.setOn(true)
            let call = AgentToolCall(token: try token(), session: ExternalAgentToolCatalog.session(for: "Hermes"),
                                     tool: SessionToolCatalog.createTask, arguments: .object(["prompt": .string("Go")]))
            let endpoint = try XCTUnwrap(WindowsExternalAgentPipe.endpoint(in: pipePath))
            let pipe = try WindowsNamedPipe.connect(path: endpoint, timeout: 30)
            XCTAssertTrue(WindowsPrivateFolder.isOwnedByThisUser(pipe.handle))
            try pipe.write(AgentToolFraming.frame(body: JSONEncoder().encode(call)), timeout: 5_000)
            try await eventually { bridge.approvals.count == 1 }
            if speaks { try pipe.write(Data([1]), timeout: 5_000) } else { pipe.close() }
            try await eventually { bridge.approvals.isEmpty }
            if speaks { pipe.close() }
            XCTAssertEqual(host.calls, [])
            bridge.setOn(false)
        }
    }

    func testTheCommandIsQuotedTheWindowsWay() {
        let bridge = bridge(Host())
        XCTAssertEqual(bridge.command(client: "Claude Desktop"),
                       #""C:\Users\Some One\YardletApp\current\yardlet-mcp.exe" --external-client "Claude Desktop""#)
        XCTAssertTrue(bridge.command(client: "Hermes").hasSuffix("--external-client Hermes"))
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !condition() {
            guard Date() < deadline else { return XCTFail("It did not happen in 30 seconds") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
