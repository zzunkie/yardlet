import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsStateFileTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appending(path: "state.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-state-\(Foundation.UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: file)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testAFileAnotherProgramReadsForAMomentIsSaved() throws {
        let reader = try openedByAnotherProgram()
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.05)
            CloseHandle(reader.handle)
        }
        try StateFile.write(Data("new".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    func testAFileThatStaysOpenIsReportedAsNotSaved() throws {
        let reader = try openedByAnotherProgram()
        defer { CloseHandle(reader.handle) }
        XCTAssertThrowsError(try StateFile.write(Data("new".utf8), to: file))
    }

    func testOnlyOldUnfinishedSavesAreRemoved() throws {
        let inside = folder.appending(path: "drafts", directoryHint: .isDirectory)
        let deeper = inside.appending(path: "task", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deeper, withIntermediateDirectories: true)
        let old = [folder.appending(path: ".dat.nosync3A58.a23940"), inside.appending(path: ".dat.nosync1C.b00001")]
        let kept = [folder.appending(path: ".dat.nosync3A58.a23941"), folder.appending(path: ".dat.nosync.txt"),
                    folder.appending(path: "x.dat.nosync3A58.a23940"), deeper.appending(path: ".dat.nosync3A58.a23940")]
        for url in old + kept { try Data("a".utf8).write(to: url) }
        let now = Date()
        for url in old + kept.dropFirst() {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-1_000)],
                                                  ofItemAtPath: url.path(percentEncoded: false))
        }
        XCTAssertEqual(WindowsUnfinishedSaves.remove(in: folder, before: now.addingTimeInterval(-500)), 2)
        XCTAssertEqual(old.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }, [])
        XCTAssertEqual(kept.filter { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    func testADamagedFileIsKeptNextToTheNewOne() throws {
        XCTAssertNil(try StateFile.readOrSetAside(folder.appending(path: "none.json")) { $0 })
        XCTAssertNil(try StateFile.readOrSetAside(file) { try JSONDecoder().decode([String].self, from: $0) })
        try StateFile.write(Data("[]".utf8), to: file)
        XCTAssertEqual(try StateFile.readOrSetAside(file) { try JSONDecoder().decode([String].self, from: $0) }, [])
        XCTAssertEqual(try setAside("state"), [Data("old".utf8)])
    }

    @MainActor
    func testDraftsAreSavedAgainAfterTheirFileWasDamaged() throws {
        let repository = FileComposerDraftRepository(directoryURL: folder)
        try Data("{broken".utf8).write(to: repository.fileURL)
        let drafts = ComposerDrafts(repository: repository)
        XCTAssertNil(drafts.storageFailure)
        drafts.home.text = "새 초안"
        drafts.persistNow()
        StateFileWriter.shared.flush()
        XCTAssertEqual(try repository.load().home.text, "새 초안")
        XCTAssertEqual(try setAside("drafts"), [Data("{broken".utf8)])
    }

    func testADamagedConversationIsKeptNextToTheNewOne() throws {
        let id = Foundation.UUID()
        let entries = ["하나", "둘", "셋"].map { TranscriptEntry(content: .plan($0)) }
        let first = FileTranscriptRepository(directoryURL: folder)
        first.save(Array(entries.prefix(1)), for: id)
        first.save(Array(entries.prefix(2)), for: id)
        try Data("[{".utf8).write(to: folder.appending(path: "\(id.uuidString).json"))
        let second = FileTranscriptRepository(directoryURL: folder)
        XCTAssertEqual(second.load(for: id), [])
        second.save([entries[2]], for: id)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: folder).load(for: id).map(\.id), [entries[2].id])
        XCTAssertEqual(try setAside(id.uuidString).count, 2)
    }

    @MainActor
    func testDamagedSiteChoicesAndAddressesAreKept() throws {
        let sites = folder.appending(path: "sites.json"), addresses = folder.appending(path: "addresses.json")
        for file in [sites, addresses] { try Data("{".utf8).write(to: file) }
        WebPageSiteChoices(file: sites).setPopups(allowed: true, from: "https://example.test", profile: nil)
        let history = BrowserAddressHistory(file: addresses)
        history.noteVisit("https://example.test/", typed: true)
        history.save(waiting: true)
        XCTAssertTrue(WebPageSiteChoices(file: sites).allowsPopups(from: "https://example.test", profile: nil))
        for name in ["sites", "addresses"] { XCTAssertEqual(try setAside(name), [Data("{".utf8)]) }
    }

    func testADamagedListOfPairedPhonesIsKept() async throws {
        let devices = folder.appending(path: "devices.json")
        try Data("{".utf8).write(to: devices)
        let store = RemoteDeviceStore(fileURL: devices)
        _ = await store.addSecure(name: "전화", publicKey: Data(count: 32), platform: nil)
        let known = await RemoteDeviceStore(fileURL: devices).all()
        XCTAssertEqual(known.map(\.name), ["전화"])
        XCTAssertEqual(try setAside("devices"), [Data("{".utf8)])
    }

    func testUsageIsCountedAnewWhenItsDatabaseIsDamaged() async throws {
        let ledger = TokenUsageLedger(directory: folder, roots: .init())
        let database = await ledger.databaseURL
        let damaged = Data(repeating: 7, count: 4096)
        try damaged.write(to: database)
        await ledger.start { _ in }
        XCTAssertEqual(try setAside("usage"), [damaged])
        XCTAssertEqual(try TokenUsageStore(url: database).fileStates(), [:])
    }

    private func setAside(_ name: String) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(name)-unreadable-") }
            .map { try Data(contentsOf: $0) }
    }

    private struct Reader: @unchecked Sendable {
        let handle: HANDLE
    }

    private func openedByAnotherProgram() throws -> Reader {
        let handle = file.withUnsafeFileSystemRepresentation { path in
            String(cString: path!).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
            }
        }
        return Reader(handle: try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle))
    }
}
