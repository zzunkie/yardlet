import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAgentNeedsTests: XCTestCase {
    private var folder = URL(filePath: "C:/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "needs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func isUrgent(_ harness: HarnessKind, _ environment: [String: String] = [:]) -> Bool? {
        WindowsGitBash.need(of: harness, environment: environment, lookup: .windows())?.isUrgent
    }

    func testTellsWhichAgentsNeedGitBash() {
        XCTAssertEqual(isUrgent(.kimiCode), true)
        XCTAssertEqual(isUrgent(.pi), true)
        XCTAssertEqual(isUrgent(.claudeCode), false)
        for harness in [HarnessKind.codex, .antigravityCLI, .openCode] { XCTAssertNil(isUrgent(harness)) }
        XCTAssertNil(isUrgent(.kimiCode, ["kimi_shell_path": "D:\\tools\\bash.exe"]))
        XCTAssertEqual(isUrgent(.kimiCode, ["KIMI_SHELL_PATH": ""]), true)
    }

    func testABashOfWindowsItselfDoesNotCount() throws {
        let system = folder.appending(path: "Windows/System32", directoryHint: .isDirectory)
        let own = folder.appending(path: "msys/bin", directoryHint: .isDirectory)
        for place in [system, own] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data().write(to: place.appending(path: "bash.exe"))
        }
        let root = folder.appending(path: "Windows").nativePath
        XCTAssertEqual(isUrgent(.pi, ["SystemRoot": root, "Path": system.nativePath]), true, "It would run commands in Linux")
        XCTAssertNil(isUrgent(.pi, ["SystemRoot": root, "Path": own.nativePath + ";" + system.nativePath]))
        XCTAssertEqual(isUrgent(.kimiCode, ["SystemRoot": root, "Path": own.nativePath]), true)
    }

    func testAServerThatFailedKeepsItsReason() throws {
        let claude = try XCTUnwrap(ClaudeMCPServers.fromStatus(.object(["mcpServers": .array([
            .object(["name": .string("files"), "status": .string("failed"), "error": .string("spawn npx\r\n  ENOENT ")]),
            .object(["name": .string("mail"), "status": .string("connected"), "error": .string("old")]),
            .object(["name": .string("web"), "status": .string("failed")])
        ])])))
        XCTAssertEqual(claude.map(\.failure), ["spawn npx ENOENT", nil, nil])
        let codex = CodexMCPServers.decode(.object(["data": .array([
            .object(["name": .string("files"), "toolsError": .string(String(repeating: "x", count: 400))]),
            .object(["name": .string("mail"), "runtimeStatus": .string("connected"), "toolsError": .null])
        ])])).servers
        XCTAssertEqual(codex.map(\.state), [.failed, .connected])
        XCTAssertEqual(codex.first?.failure?.count, 301)
        let list = try XCTUnwrap(ComposerConnectorList.make(ComposerConnectorsSlot(sessionServers: claude, carriesYardletConnectors: false),
                                                            connectors: []))
        XCTAssertEqual(list.rows.first { $0.name == "files" }?.failure, "spawn npx ENOENT")
        XCTAssertNil(list.rows.first { $0.name == "mail" }?.failure)
        let standIn = try XCTUnwrap(ComposerConnectorList.make(ComposerConnectorsSlot(sessionServers: claude, carriesYardletConnectors: false),
                                                               connectors: [], standInServerNames: ["files"]))
        XCTAssertNil(standIn.rows.first { $0.name == "files" }?.failure)
    }
}
