import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostFilePointsTests: XCTestCase {
    private func refusal(_ ask: () async throws -> Void) async -> String? {
        do {
            try await ask()
            return nil
        } catch { return error.localizedDescription }
    }

    func testFilesOfAHostThatIsAwayAreNeitherListedNorRestored() async {
        let host = RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                                   clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        let session = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder, title: "Badges")
        let point = ClaudeConversationPoint(id: "point", text: "", previousAssistantID: nil, hasAttachments: false,
                                            precedingEntries: [])
        let result = HarnessFileRewindResult(canRewind: true, error: nil, filesChanged: ["a.swift"], insertions: 1, deletions: 0,
                                             skippedLinks: nil, inFlight: nil)
        let preview = FileRewindPreview(id: UUID(), session: session, point: point, result: result, fileFingerprints: [:])
        let away = L10n.format("Can't reach %@ right now.", "Studio")

        let listed = await refusal { _ = try await host.filePoints(in: "task") }
        XCTAssertEqual(listed, away)
        let shown = await refusal { _ = try await host.previewFiles("point", in: "task", session: session) }
        XCTAssertEqual(shown, away)
        let restored = await refusal { _ = try await host.restoreFiles(preview, in: "task") }
        XCTAssertEqual(restored, away)
    }
}
