import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsClaudeRestoreTests: XCTestCase {
    private let refusal = HarnessAdapterError.requestRefused("No file checkpoint found for this message.")

    private func opened(_ transport: RestoringClaude) async throws -> (ClaudeAdapter, HarnessSessionHandle) {
        let adapter = ClaudeAdapter(executableURL: URL(filePath: "C:/claude.exe"), transportFactory: { _ in transport })
        let handle = try await adapter.createSession(.init(localSessionID: UUID(), workspaceURL: URL(filePath: "C:/work"),
                                                           initialPrompt: nil))
        return (adapter, handle)
    }

    private func restoreError(_ adapter: ClaudeAdapter, _ handle: HarnessSessionHandle) async throws -> HarnessAdapterError? {
        let message = UUID().uuidString
        let preview = try await adapter.previewFileRewind(userMessageID: message, in: handle)
        do {
            _ = try await adapter.restoreFiles(userMessageID: message, expecting: preview, in: handle)
            return nil
        } catch { return error as? HarnessAdapterError }
    }

    func testAConversationGoesOnAfterClaudeRefusedToRestoreFiles() async throws {
        let transport = RestoringClaude(refusal)
        let (adapter, handle) = try await opened(transport)
        let error = try await restoreError(adapter, handle)
        XCTAssertEqual(error, refusal)
        XCTAssertEqual(error?.localizedDescription, "No file checkpoint found for this message.")
        try await adapter.send("Go on", to: handle)
        let sent = await transport.sent
        XCTAssertEqual(sent, 1)
        await adapter.close(handle)
    }

    func testFilesCanBeRestoredAfterARefusal() async throws {
        let transport = RestoringClaude(refusal)
        let (adapter, handle) = try await opened(transport)
        _ = try await restoreError(adapter, handle)
        await transport.answer(with: nil)
        let error = try await restoreError(adapter, handle)
        XCTAssertNil(error)
        await adapter.close(handle)
    }

    func testNothingIsSentWhileItIsNotKnownHowARestoreEnded() async throws {
        let transport = RestoringClaude(.invalidProviderEvent("Claude request timed out"))
        let (adapter, handle) = try await opened(transport)
        let error = try await restoreError(adapter, handle)
        XCTAssertNotNil(error)
        do {
            try await adapter.send("Go on", to: handle)
            XCTFail("a message raced the restore")
        } catch {}
        let sent = await transport.sent
        XCTAssertEqual(sent, 0)
        await adapter.close(handle)
    }
}

private actor RestoringClaude: ClaudeTransport {
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation
    private var error: HarnessAdapterError?
    private(set) var sent = 0

    init(_ error: HarnessAdapterError?) {
        self.error = error
        (stream, continuation) = AsyncStream.makeStream(of: ClaudeRawFrame.self)
    }

    func answer(with error: HarnessAdapterError?) { self.error = error }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        guard value["request"]?["subtype"]?.stringValue == "rewind_files" else { return .object([:]) }
        if let error, value["request"]?["dry_run"] == .bool(false) { throw error }
        return .object(["canRewind": .bool(true), "filesChanged": .array([.string("main.swift")]),
                        "insertions": .integer(1), "deletions": .integer(2)])
    }

    func send(_ value: JSONValue) async throws { sent += 1 }

    func messages() async -> AsyncStream<ClaudeRawFrame> { stream }

    func stop() async { continuation.finish() }
}
