import Foundation
import XCTest
@testable import NativeHarnessClient

private final class SlowApprovals: CodexPendingServerRequestRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [UUID: [CodexPendingServerRequest]] = [:]
    private var writes = 0
    private var writesOnMain = 0

    var counts: (writes: Int, onMain: Int) { lock.withLock { (writes, writesOnMain) } }

    func load(for sessionID: UUID) -> [CodexPendingServerRequest] { lock.withLock { kept[sessionID] ?? [] } }

    func save(_ requests: [CodexPendingServerRequest], for sessionID: UUID) {
        Thread.sleep(forTimeInterval: 0.02)
        write(requests, for: sessionID)
    }

    func remove(for sessionID: UUID) { write(nil, for: sessionID) }

    private func write(_ requests: [CodexPendingServerRequest]?, for sessionID: UUID) {
        let isMain = Thread.isMainThread
        lock.withLock {
            kept[sessionID] = requests
            writes += 1
            if isMain { writesOnMain += 1 }
        }
    }
}

@MainActor
final class WindowsSavedApprovalTests: XCTestCase {
    private func approvals(_ count: Int) -> [CodexPendingServerRequest] {
        (0..<count).map { index in
            CodexPendingServerRequest(CodexServerRequestState(
                id: "s:\(index)", method: "item/commandExecution/requestApproval", kind: .commandExecutionApproval,
                threadID: "thread", turnID: "turn", itemID: nil, params: .object(["command": .string("swift test")]),
                resolution: index == count - 1 ? .pending : .resolved(.object(["decision": .string("accept")]))))
        }
    }

    func testTheNewestApprovalsAreWrittenAwayFromTheWindowAndBeforeQuitting() {
        let saved = SlowApprovals(), repository = CachedCodexPendingServerRequestRepository(saved), task = UUID()
        for count in 1...50 { repository.save(approvals(count), for: task) }
        XCTAssertEqual(repository.load(for: task), approvals(50))
        repository.flush()
        XCTAssertEqual(saved.load(for: task), approvals(50))
        XCTAssertLessThan(saved.counts.writes, 50)
        XCTAssertEqual(saved.counts.onMain, 0)
    }

    func testApprovalsOfADeletedTaskDoNotComeBack() async {
        let saved = SlowApprovals(), repository = CachedCodexPendingServerRequestRepository(saved)
        let deleted = UUID(), kept = UUID()
        repository.save(approvals(3), for: deleted)
        repository.save(approvals(2), for: kept)
        repository.remove(for: deleted)
        await repository.flushed()
        XCTAssertEqual(repository.load(for: deleted), [])
        XCTAssertEqual(saved.load(for: deleted), [])
        XCTAssertEqual(saved.load(for: kept), approvals(2))
    }

    func testWhatWasWrittenLastIsInTheSettingsFileAfterQuitting() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-approvals-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = try XCTUnwrap(UserDefaults(suiteName: folder.appending(path: "earlier").nativePath)), task = UUID()
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: empty) as? WindowsPreferences)
        let repository = CachedCodexPendingServerRequestRepository(
            UserDefaultsCodexPendingServerRequestRepository(defaults: preferences))
        repository.save(approvals(1), for: task)
        repository.save(approvals(4), for: task)
        repository.flush()
        XCTAssertTrue(preferences.writeNow())
        let file = folder.appending(path: WindowsPreferences.fileName).appendingPathExtension("plist")
        let saved = try XCTUnwrap(StateFile.data(file))
        let values = try XCTUnwrap(PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: Any])
        let written = try XCTUnwrap(values["NativeHarnessClient.codexPendingRequests." + task.uuidString] as? Data)
        XCTAssertEqual(try JSONDecoder().decode([CodexPendingServerRequest].self, from: written), approvals(4))
    }
}
