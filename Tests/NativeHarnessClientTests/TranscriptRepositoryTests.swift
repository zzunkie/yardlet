import Foundation
import XCTest
@testable import NativeHarnessClient

final class TranscriptRepositoryTests: XCTestCase {
    func testFileRepositoryRoundTripsAndRemovesBoundedSnapshot() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptRepositoryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let repository = FileTranscriptRepository(directoryURL: rootURL)
        let sessionID = UUID()
        let entries = [
            TranscriptEntry(content: .user(text: "question")),
            TranscriptEntry(content: .assistant(text: "answer", isStreaming: false))
        ]

        repository.save(entries, for: sessionID)
        XCTAssertEqual(repository.load(for: sessionID), entries)

        repository.remove(for: sessionID)
        XCTAssertTrue(repository.load(for: sessionID).isEmpty)
    }

    func testStreamingSavesWriteWhatChangedNotTheWholeHistory() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptStreamingTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let repository = FileTranscriptRepository(directoryURL: rootURL)
        let sessionID = UUID()
        let output = String(repeating: "a line of a tool's output\n", count: 300)
        var entries: [TranscriptEntry] = []
        for index in 0..<300 {
            if index % 30 == 0 { entries.append(TranscriptEntry(content: .user(text: "request \(index)"))) }
            entries.append(TranscriptEntry(content: .activity(HarnessActivity(
                id: "call-\(index)", kind: "command", title: "Run", input: "make \(index)", output: output),
                state: .completed)))
            if index % 10 == 0 { entries.append(TranscriptEntry(content: .assistant(text: "Done \(index).", isStreaming: false))) }
        }
        repository.save(entries, for: sessionID)
        let history = try JSONEncoder().encode(entries).count

        var files: [String: (inode: UInt64, size: Int)] = [:]
        func written() throws -> Int {
            var bytes = 0
            for name in try FileManager.default.contentsOfDirectory(atPath: rootURL.path) {
                let attributes = try FileManager.default.attributesOfItem(atPath: rootURL.appending(path: name).path)
                let file = (inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                            size: (attributes[.size] as? NSNumber)?.intValue ?? 0)
                if let before = files[name], before.inode == file.inode { bytes += max(0, file.size - before.size) }
                else { bytes += file.size }
                files[name] = file
            }
            return bytes
        }
        _ = try written()

        entries.append(TranscriptEntry(content: .user(text: "One more change")))
        let answer = TranscriptEntry(content: .assistant(text: "", isStreaming: true))
        entries.append(answer)
        var text = ""
        var bytes = 0
        for second in 1...60 {
            text += "Another sentence of the answer as it streams in. "
            entries[entries.lastIndex { $0.id == answer.id }!].content = .assistant(text: text, isStreaming: true)
            if second % 10 == 0 {
                let call = HarnessActivity(id: "turn-\(second)", kind: "command", title: "Run", input: "test")
                entries.append(TranscriptEntry(content: .activity(call, state: .running)))
                repository.save(entries, for: sessionID)
                bytes += try written()
                var done = call
                done.output = output
                entries[entries.count - 1].content = .activity(done, state: .completed)
            }
            repository.save(entries, for: sessionID)
            bytes += try written()
        }
        XCTAssertLessThan(bytes, history / 4, "A turn of a minute wrote \(bytes) bytes over a history of \(history)")
        XCTAssertEqual(FileTranscriptRepository(directoryURL: rootURL).load(for: sessionID), Array(entries.suffix(500)))

        let rewound = Array(entries.prefix(40)) + [TranscriptEntry(content: .user(text: "Instead, this"))]
        repository.save(rewound, for: sessionID)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: rootURL).load(for: sessionID), rewound)
        repository.remove(for: sessionID)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rootURL.path), [])
    }

    func testADamagedConversationIsSetAsideBeforeItIsReplaced() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptDamagedTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let sessionID = UUID()
        let entries = ["one", "two", "three", "four"].map { TranscriptEntry(content: .user(text: $0)) }
        let first = FileTranscriptRepository(directoryURL: rootURL)
        for count in 1...3 { first.save(Array(entries.prefix(count)), for: sessionID) }
        let snapshot = rootURL.appending(path: "\(sessionID.uuidString).json")
        let changes = rootURL.appending(path: "\(sessionID.uuidString).jsonl")
        let whole = try Data(contentsOf: changes)
        func aside(_ type: String) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: rootURL.path)
                .filter { $0.hasPrefix("\(sessionID.uuidString)-unreadable-") && $0.hasSuffix(".\(type)") }
        }

        var lines = whole.split(separator: 10)
        lines[1] = Data("damaged".utf8)
        let cut = Data(lines.joined(separator: [10])) + Data([10])
        try cut.write(to: changes)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: rootURL).load(for: sessionID), [entries[0], entries[2]])
        XCTAssertEqual(try aside("jsonl").count, 1)
        for name in try aside("jsonl") { try FileManager.default.removeItem(at: rootURL.appending(path: name)) }

        let damaged = Data("[{\"id\":".utf8)
        try damaged.write(to: snapshot)
        let second = FileTranscriptRepository(directoryURL: rootURL)
        XCTAssertEqual(second.load(for: sessionID), [])
        second.save([entries[3]], for: sessionID)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: rootURL).load(for: sessionID), [entries[3]])
        XCTAssertEqual(try Data(contentsOf: rootURL.appending(path: try XCTUnwrap(aside("json").first))), damaged)
        XCTAssertEqual(try Data(contentsOf: rootURL.appending(path: try XCTUnwrap(aside("jsonl").first))), cut)
    }

    func testMigratingRepositoryMovesLegacySnapshotAfterVerifiedPrimaryWrite() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptMigrationTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        let sessionID = UUID()
        let legacy = UserDefaultsTranscriptRepository(defaults: defaults, keyPrefix: "legacy.")
        let primary = FileTranscriptRepository(directoryURL: rootURL)
        let repository = MigratingTranscriptRepository(primary: primary, legacy: legacy)
        let entries = [TranscriptEntry(content: .user(text: "migrate me"))]
        legacy.save(entries, for: sessionID)

        XCTAssertEqual(repository.load(for: sessionID), entries)
        XCTAssertEqual(primary.load(for: sessionID), entries)
        XCTAssertTrue(legacy.load(for: sessionID).isEmpty)
    }

    func testSavingAndRemovingWithoutALegacySnapshotDoNotWriteUserDefaults() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptNoDefaultsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests")))
        let repository = MigratingTranscriptRepository(
            primary: FileTranscriptRepository(directoryURL: rootURL),
            legacy: UserDefaultsTranscriptRepository(defaults: defaults, keyPrefix: "legacy."))
        var changes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        let sessionID = UUID()
        for index in 0..<5 {
            repository.save([TranscriptEntry(content: .user(text: "turn \(index)"))], for: sessionID)
        }
        repository.remove(for: sessionID)
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(repository.load(for: sessionID).isEmpty)
    }

    @MainActor
    func testMovingALegacySnapshotOnTheSnapshotQueueDoesNotWaitForTheWaitingMainThread() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "YardletTranscriptMainWaitTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let suite = testDefaultsSuite("NativeHarnessClientTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: MenuBarPreference.key)
        let item = MenuBarStatusItem(controller: MenuBarMenuController(content: { .empty }, actions: .init()),
                                     defaults: defaults)
        defer { withExtendedLifetime(item) {} }
        let legacy = UserDefaultsTranscriptRepository(defaults: defaults, keyPrefix: "legacy.")
        let sessionID = UUID()
        let entries = [TranscriptEntry(content: .user(text: "moved while the main thread waits"))]
        legacy.save(entries, for: sessionID)
        let repository = SendableRepository(base: MigratingTranscriptRepository(
            primary: FileTranscriptRepository(directoryURL: rootURL), legacy: legacy))

        let read = DispatchSemaphore(value: 0)
        DispatchQueue(label: "TranscriptRepositoryTests.snapshots").async {
            _ = repository.base.load(for: sessionID)
            read.signal()
        }
        let finished = read.wait(timeout: .now() + 2) == .success
        if !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(finished, "Removing the legacy copy waited for the main thread")
        XCTAssertTrue(legacy.load(for: sessionID).isEmpty)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: rootURL).load(for: sessionID), entries)
    }
}

private struct SendableRepository: @unchecked Sendable {
    let base: MigratingTranscriptRepository
}
