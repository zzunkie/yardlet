import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

final class WindowsNamedPipeTests: XCTestCase {
    func testAnswersACallAndNamesTheCallingProcess() throws {
        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        let peers = Peers()
        let listener = try WindowsNamedPipeListener(path: endpoint) { body, peer in
            peers.add(peer)
            return Data("echo:".utf8) + body
        }
        defer { listener.stop() }

        let large = Data(repeating: 7, count: 300_000)
        for body in [Data("hello".utf8), large] {
            let reply = try WindowsNamedPipe.exchange(path: endpoint, request: body, timeout: 10,
                                                      maximumReplyLength: AgentToolFraming.maximumResultLength,
                                                      server: Int32(bitPattern: GetCurrentProcessId()))
            XCTAssertEqual(reply, Data("echo:".utf8) + body)
        }
        XCTAssertEqual(peers.all, [Int32(bitPattern: GetCurrentProcessId()), Int32(bitPattern: GetCurrentProcessId())])
        XCTAssertThrowsError(try WindowsNamedPipeListener(path: endpoint) { _, _ in Data() })
    }

    func testAnswersCallsThatFollowEachOtherAtOnce() throws {
        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        let listener = try WindowsNamedPipeListener(path: endpoint) { body, _ in body }
        defer { listener.stop() }

        for index in 0..<200 {
            let body = Data("call \(index)".utf8)
            let reply = try WindowsNamedPipe.exchange(path: endpoint, request: body, timeout: 10,
                                                      maximumReplyLength: AgentToolFraming.maximumResultLength)
            XCTAssertEqual(reply, body)
        }
    }

    @MainActor
    func testOffersTheServerWhenTheHelperIsAnExe() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Yardlet-test-\(UUID().uuidString)",
                                                                      directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appending(path: "\(AgentToolEnvironment.executableName).exe")
        XCTAssertTrue(FileManager.default.createFile(atPath: helper.path(percentEncoded: false), contents: Data()))
        var environment = AgentToolBroker.Environment(executableURL: helper,
                                                      endpoint: WindowsNamedPipe.endpoint(prefix: "Yardlet-test-"),
                                                      privateDirectory: folder)
        environment.isEnabled = { true }
        let broker = AgentToolBroker(environment: environment,
                                     tools: BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil }))

        let launch = broker.agentToolServer(for: UUID(), workspaceRoots: [])
        XCTAssertEqual(launch?.command, helper.nativePath)
    }

    func testTellsNothingListeningFromAnotherServer() throws {
        let missing = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        XCTAssertThrowsError(try WindowsNamedPipe.exchange(path: missing, request: Data("x".utf8), timeout: 2,
                                                           maximumReplyLength: 64)) { error in
            XCTAssertTrue((error as? UnixSocketError)?.meansNothingIsListening == true, "\(error)")
        }

        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        let listener = try WindowsNamedPipeListener(path: endpoint) { body, _ in body }
        defer { listener.stop() }
        XCTAssertThrowsError(try WindowsNamedPipe.exchange(path: endpoint, request: Data("x".utf8), timeout: 2,
                                                           maximumReplyLength: 64, server: 4)) { error in
            XCTAssertEqual(error as? UnixSocketError, .unexpectedPeer(endpoint))
        }
    }

    func testCancelsTheWorkWhenTheCallerHangsUp() async throws {
        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        let cancelled = expectation(description: "The call's work was cancelled")
        let listener = try WindowsNamedPipeListener(path: endpoint, cancelsOnHangUp: true) { _, _ in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            cancelled.fulfill()
            return Data()
        }
        defer { listener.stop() }

        let pipe = try WindowsNamedPipe.connect(path: endpoint, timeout: 5)
        try pipe.write(AgentToolFraming.frame(body: Data("wait".utf8)), timeout: 5_000)
        try await Task.sleep(for: .milliseconds(200))
        pipe.close()
        await fulfillment(of: [cancelled], timeout: 10)
    }

    func testStoppingReleasesTheName() throws {
        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        let listener = try WindowsNamedPipeListener(path: endpoint) { body, _ in body }
        listener.stop()
        let deadline = Date().addingTimeInterval(5)
        var reopened: WindowsNamedPipeListener?
        while reopened == nil, Date() < deadline {
            reopened = try? WindowsNamedPipeListener(path: endpoint) { body, _ in body }
            if reopened == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        XCTAssertNotNil(reopened)
        reopened?.stop()
    }
}

private final class Peers: @unchecked Sendable {
    private let lock = NSLock()
    private var peers: [Int32?] = []

    func add(_ peer: Int32?) {
        lock.withLock { peers.append(peer) }
    }

    var all: [Int32?] {
        lock.withLock { peers }
    }
}
