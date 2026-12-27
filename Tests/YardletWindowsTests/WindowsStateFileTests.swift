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
        XCTAssertThrowsError(try StateFile.write(Data("new".utf8), to: file)) {
            XCTAssertEqual(WindowsSystemErrorWords.of($0 as NSError), WindowsErrorWords.known(DWORD(ERROR_SHARING_VIOLATION), about: "state.json"))
        }
        XCTAssertEqual(try names(in: folder), ["state.json"])
    }

    func testAFolderWithAKoreanNameIsSavedToAlthoughAnUnfinishedSaveIsLeftInIt() throws {
        let korean = folder.appending(path: "한글 저장", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: korean, withIntermediateDirectories: true)
        let thread = String(repeating: "0", count: max(0, 5 - "\(GetCurrentThreadId())".count)) + "\(GetCurrentThreadId())"
        let left = ".dat.nosync\(String(GetCurrentProcessId(), radix: 16, uppercase: true)).a\(thread)"
        try Data("left".utf8).write(to: korean.appending(path: left))
        let saved = korean.appending(path: "state.json")
        for words in ["하나", "둘"] {
            try StateFile.write(Data(words.utf8), to: saved)
            XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), words)
        }
        XCTAssertEqual(try names(in: korean), [left, "state.json"])
    }

    func testAFileIsReplacedWhileAnotherProgramReadsItAndAllowsThat() throws {
        let reader = try openedByAnotherProgram(sharing: FILE_SHARE_READ | FILE_SHARE_DELETE)
        defer { CloseHandle(reader.handle) }
        try StateFile.write(Data("new".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    func testAProtectedFileAndOneWithALongPathAreReplaced() throws {
        let deep = (1...6).reduce(folder!) { url, _ in url.appending(path: String(repeating: "깊", count: 40), directoryHint: .isDirectory) }
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        let far = deep.appending(path: "state.json")
        for words in ["old", "new"] { try StateFile.write(Data(words.utf8), to: far) }
        XCTAssertEqual(try Data(contentsOf: far), Data("new".utf8))
        XCTAssertEqual(try names(in: deep), ["state.json"])
        _ = file.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) }
        try StateFile.write(Data("new".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    func testAProtectedFolderInTheWayStaysAsItWas() throws {
        let inTheWay = folder.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)
        let attributes = { inTheWay.nativePath.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } }
        _ = inTheWay.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) }
        let before = attributes()
        XCTAssertThrowsError(try StateFile.write(Data("new".utf8), to: inTheWay))
        XCTAssertEqual(attributes(), before)
        XCTAssertEqual(try names(in: folder), ["folder", "state.json"])
        _ = inTheWay.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) }
    }

    func testAFolderThatIsGoneIsReportedAtOnce() {
        let start = Date()
        let gone = folder.appending(path: "gone/state.json", directoryHint: .notDirectory)
        XCTAssertFalse(KeptFile.exists(gone))
        XCTAssertThrowsError(try KeptFile.replace(gone, with: Data("new".utf8))) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileNoSuchFile)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
    }

    func testAPlaceOnAShareKeepsItsServer() {
        let name = String(repeating: "a", count: 240)
        let places = [#"\\server\share\pic.png"#: #"\\server\share\pic.png"#, #"C:\a\..\b\pic.png"#: #"C:\b\pic.png"#,
                      #"\\server\share\"# + name: #"\\?\UNC\server\share\"# + name, #"C:\"# + name: #"\\?\C:\"# + name]
        for (path, expected) in places {
            let wide = KeptFile.wide(URL(filePath: path, directoryHint: .notDirectory))
            XCTAssertEqual(String(decoding: wide.dropLast(), as: UTF16.self), expected)
        }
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

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).sorted()
    }

    private func setAside(_ name: String) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(name)-unreadable-") }
            .map { try Data(contentsOf: $0) }
    }

    private struct Reader: @unchecked Sendable {
        let handle: HANDLE
    }

    private func openedByAnotherProgram(sharing: Int32 = FILE_SHARE_READ) throws -> Reader {
        let handle = file.withUnsafeFileSystemRepresentation { path in
            String(cString: path!).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), 0, nil)
            }
        }
        return Reader(handle: try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle))
    }
}
