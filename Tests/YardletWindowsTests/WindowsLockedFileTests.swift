import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsLockedFileTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 잠김 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private struct Holder: @unchecked Sendable {
        let handle: HANDLE

        func letGo(after seconds: TimeInterval) {
            Thread.detachNewThread {
                Thread.sleep(forTimeInterval: seconds)
                CloseHandle(handle)
            }
        }
    }

    private func hold(_ file: URL, sharing: Int32 = 0) throws -> Holder {
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        return Holder(handle: try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle))
    }

    private func file(_ name: String, _ words: String = "old") throws -> URL {
        let file = folder.appending(path: name)
        try Data(words.utf8).write(to: file)
        return file
    }

    private func words(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? []).sorted() }

    func testAFileNobodyMayOpenIsThereAndIsReadWhenItIsFree() throws {
        let file = try file("state.json")
        XCTAssertFalse(KeptFile.exists(folder.appending(path: "none.json")))
        XCTAssertNil(try KeptFile.read(folder.appending(path: "none.json")))
        let holder = try hold(file)
        XCTAssertTrue(KeptFile.exists(file))
        holder.letGo(after: 0.2)
        XCTAssertEqual(try KeptFile.read(file), Data("old".utf8))
    }

    func testAFileThatCouldNotBeReadIsKeptBeforeItIsReplaced() throws {
        let file = try file("state.json")
        let holder = try hold(file)
        XCTAssertThrowsError(try StateFile.data(file))
        XCTAssertThrowsError(try StateFile.write(Data("new".utf8), to: file))
        CloseHandle(holder.handle)
        XCTAssertEqual(try words(file), "old")
        try StateFile.write(Data("new".utf8), to: file)
        XCTAssertEqual(try words(file), "new")
        let kept = try XCTUnwrap(names.first { $0.hasPrefix("state-unreadable-") })
        XCTAssertEqual(try words(folder.appending(path: kept)), "old")
        try StateFile.write(Data("newer".utf8), to: file)
        XCTAssertEqual(names.count, 2)
    }

    func testAWriteThatFailedIsDoneLater() throws {
        let file = try file("state.json")
        let writer = StateFileWriter(retryDelay: 0.1)
        let holder = try hold(file, sharing: FILE_SHARE_READ)
        writer.write(file) { try Data("new".utf8).write(to: file, options: .atomic) }
        writer.flush()
        XCTAssertEqual(try words(file), "old")
        CloseHandle(holder.handle)
        XCTAssertTrue(waits { (try? self.words(file)) == "new" })
    }

    func testAFailedWriteIsDoneAtTheEndAndNeverOverANewerOne() throws {
        let file = try file("state.json")
        let writer = StateFileWriter(retryDelay: 60)
        let holder = try hold(file, sharing: FILE_SHARE_READ)
        writer.write(file) { try Data("first".utf8).write(to: file, options: .atomic) }
        writer.flush()
        CloseHandle(holder.handle)
        writer.finish()
        XCTAssertEqual(try words(file), "first")
        let again = try hold(file, sharing: FILE_SHARE_READ)
        writer.write(file) { try Data("second".utf8).write(to: file, options: .atomic) }
        writer.flush()
        CloseHandle(again.handle)
        writer.write(file) { try Data("third".utf8).write(to: file, options: .atomic) }
        writer.finish()
        XCTAssertEqual(try words(file), "third")
    }

    func testAWriteIntoAFolderThatIsGoneIsGivenUp() throws {
        let inside = folder.appending(path: "host/panels.json")
        let writer = StateFileWriter(retryDelay: 60)
        writer.write(inside) { throw CocoaError(.fileWriteNoPermission) }
        writer.flush()
        writer.giveUp(in: folder.appending(path: "host", directoryHint: .isDirectory))
        writer.write(folder.appending(path: "other.json")) {}
        writer.finish()
        XCTAssertFalse(KeptFile.exists(inside))
    }

    func testAConversationThatCouldNotBeReadKeepsWhatItHeld() throws {
        let id = Foundation.UUID()
        let entries = ["하나", "둘", "셋", "넷"].map { TranscriptEntry(content: .plan($0)) }
        FileTranscriptRepository(directoryURL: folder).save(Array(entries.prefix(1)), for: id)
        let first = FileTranscriptRepository(directoryURL: folder)
        first.save(Array(entries.prefix(2)), for: id)
        let second = FileTranscriptRepository(directoryURL: folder)
        let holder = try hold(folder.appending(path: "\(id.uuidString).json"))
        XCTAssertEqual(second.load(for: id), [])
        CloseHandle(holder.handle)
        second.save([entries[2]], for: id)
        second.save([entries[2], entries[3]], for: id)
        let kept = FileTranscriptRepository(directoryURL: folder).load(for: id)
        XCTAssertEqual(kept.suffix(3).map(\.id), entries.suffix(3).map(\.id))
        XCTAssertFalse(names.contains { $0.contains("unreadable") })
    }

    func testTheChangesOfAConversationStayWhenTheirSnapshotCannotBeReplaced() throws {
        let id = Foundation.UUID()
        let entries = ["하나", "둘"].map { TranscriptEntry(content: .plan($0)) }
        let repository = FileTranscriptRepository(directoryURL: folder)
        repository.save(Array(entries.prefix(1)), for: id)
        repository.save(entries, for: id)
        XCTAssertTrue(names.contains("\(id.uuidString).jsonl"))
        let holder = try hold(folder.appending(path: "\(id.uuidString).json"), sharing: FILE_SHARE_READ)
        repository.save([TranscriptEntry(content: .plan("다른 대화"))], for: id)
        CloseHandle(holder.handle)
        XCTAssertEqual(FileTranscriptRepository(directoryURL: folder).load(for: id).map(\.id), entries.map(\.id))
    }

    @MainActor
    func testTheLastChangeOfAConversationIsSavedOnceItsFileIsFree() async throws {
        let id = Foundation.UUID()
        let files = FileTranscriptRepository(directoryURL: folder)
        let repository = MigratingTranscriptRepository(
            primary: files, legacy: FileTranscriptRepository(directoryURL: folder.appending(path: "earlier")))
        files.save([TranscriptEntry(content: .plan("하나"))], for: id)
        let writer = TranscriptSnapshotWriter(repository: repository, delay: .milliseconds(20), retryDelay: .milliseconds(50))
        let holder = try hold(folder.appending(path: "\(id.uuidString).json"), sharing: FILE_SHARE_READ)
        let last = [TranscriptEntry(content: .plan("다른 대화"))]
        writer.saveSoon(last, for: id)
        for _ in 0..<600 where !repository.isUnsaved(id) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(repository.isUnsaved(id))
        CloseHandle(holder.handle)
        for _ in 0..<600 where repository.isUnsaved(id) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(repository.isUnsaved(id))
        XCTAssertEqual(FileTranscriptRepository(directoryURL: folder).load(for: id).map(\.id), last.map(\.id))
    }

    @MainActor
    func testAConversationRepairedAtTheStartIsSavedOnceItsFileIsFree() async throws {
        let id = Foundation.UUID()
        let repository = FileTranscriptRepository(directoryURL: folder)
        repository.save([TranscriptEntry(content: .plan("하나"))], for: id)
        let writer = TranscriptSnapshotWriter(repository: repository, delay: .milliseconds(20), retryDelay: .milliseconds(50))
        let holder = try hold(folder.appending(path: "\(id.uuidString).json"), sharing: FILE_SHARE_READ)
        let repaired = [TranscriptEntry(content: .plan("둘"))]
        let restored: [Foundation.UUID: Int] = await writer.restore([id]) { _, saved in (saved.count, repaired) }
        XCTAssertEqual(restored, [id: 1])
        XCTAssertTrue(repository.isUnsaved(id))
        CloseHandle(holder.handle)
        for _ in 0..<600 where repository.isUnsaved(id) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(FileTranscriptRepository(directoryURL: folder).load(for: id).map(\.id), repaired.map(\.id))
    }

    func testAConversationThatCouldNotBeReadCountsAsSavedOnceItIs() throws {
        let id = Foundation.UUID()
        let entries = ["하나", "둘"].map { TranscriptEntry(content: .plan($0)) }
        FileTranscriptRepository(directoryURL: folder).save(Array(entries.prefix(1)), for: id)
        let repository = FileTranscriptRepository(directoryURL: folder)
        let holder = try hold(folder.appending(path: "\(id.uuidString).json"))
        XCTAssertEqual(repository.load(for: id), [])
        repository.save([entries[1]], for: id)
        XCTAssertTrue(repository.isUnsaved(id))
        CloseHandle(holder.handle)
        repository.save([entries[1]], for: id)
        XCTAssertFalse(repository.isUnsaved(id))
        XCTAssertEqual(FileTranscriptRepository(directoryURL: folder).load(for: id).map(\.id), entries.map(\.id))
    }

    func testTheTaskListIsSavedAgainOnceAnotherProgramLetsItGo() async throws {
        let index = folder.appending(path: "index.sqlite3")
        func task(_ title: String) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder, title: title)
        }
        try await SQLiteSessionRepository(databaseURL: index).upsert(task("하나"))
        let repository = try SQLiteSessionRepository(databaseURL: index)
        let holder = try hold(index, sharing: FILE_SHARE_READ)
        let shown = try await repository.loadSessions()
        XCTAssertEqual(shown.map(\.title), ["하나"])
        holder.letGo(after: 0.2)
        try await repository.upsert(task("둘"))
        let saved = try await SQLiteSessionRepository(databaseURL: index).loadSessions()
        XCTAssertEqual(Set(saved.map(\.title)), ["하나", "둘"])
    }

    func testSettingsThatCannotBeReadYetAreWaitedFor() throws {
        let plist = folder.appending(path: "\(WindowsPreferences.fileName).plist")
        try PropertyListSerialization.data(fromPropertyList: ["theme": "dark"], format: .xml, options: 0).write(to: plist)
        let earlier = try XCTUnwrap(UserDefaults(suiteName: folder.appending(path: "earlier").nativePath))
        earlier.set("light", forKey: "theme")
        let holder = try hold(plist)
        holder.letGo(after: 0.2)
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: earlier))
        XCTAssertEqual(preferences.string(forKey: "theme"), "dark")
    }

    private func settings(_ values: [String: Any], in names: [String]) throws -> [URL] {
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        return try names.map {
            let file = folder.appending(path: "\($0).plist")
            try data.write(to: file)
            return file
        }
    }

    private func openedSettings() throws -> WindowsPreferences {
        let earlier = try XCTUnwrap(UserDefaults(suiteName: folder.appending(path: "earlier").nativePath))
        return try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: earlier) as? WindowsPreferences)
    }

    private func saved(_ file: URL) throws -> NSDictionary? {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? NSDictionary
    }

    func testHeldSettingsAreTakenFromTheirCopyAndKeepEveryValue() throws {
        let files = try settings(["theme": "dark", "size": 240, "zoom": 1.25],
                                 in: [WindowsPreferences.fileName, WindowsPreferences.copyName])
        let holder = try hold(files[0])
        let preferences = try openedSettings()
        XCTAssertEqual(preferences.string(forKey: "theme"), "dark")
        XCTAssertEqual(preferences.integer(forKey: "size"), 240)
        preferences.set("light", forKey: "theme")
        preferences.removeObject(forKey: "size")
        XCTAssertFalse(preferences.writeNow())
        XCTAssertNil(preferences.object(forKey: "size"))
        CloseHandle(holder.handle)
        XCTAssertTrue(preferences.writeNow())
        XCTAssertNil(preferences.object(forKey: "size"))
        for file in files { XCTAssertEqual(try saved(file), ["theme": "light", "zoom": 1.25]) }
    }

    func testSettingsNobodyCanReadAreLeftAsTheyAre() throws {
        let files = try settings(["theme": "dark"], in: [WindowsPreferences.fileName, WindowsPreferences.copyName])
        let holders = try files.map { try hold($0) }
        let preferences = try openedSettings()
        preferences.set("light", forKey: "theme")
        for holder in holders { CloseHandle(holder.handle) }
        XCTAssertFalse(preferences.writeNow())
        XCTAssertFalse(preferences.synchronize())
        for file in files { XCTAssertEqual(try saved(file), ["theme": "dark"]) }
    }

    func testSettingsStayKnownWhileTheirFileIsHeldLater() throws {
        let files = try settings(["theme": "dark", "size": 240], in: [WindowsPreferences.fileName])
        let preferences = try openedSettings()
        for sharing in [Int32(0), FILE_SHARE_WRITE | FILE_SHARE_DELETE] {
            let holder = try hold(files[0], sharing: sharing)
            preferences.set(Int(sharing), forKey: "size")
            XCTAssertFalse(preferences.writeNow())
            XCTAssertEqual(preferences.string(forKey: "theme"), "dark")
            CloseHandle(holder.handle)
            XCTAssertTrue(preferences.writeNow())
            XCTAssertEqual(try saved(files[0]), ["theme": "dark", "size": Int(sharing)])
        }
    }

    func testTheCopyOfTheSettingsStaysWhileTheyCannotBeRead() throws {
        let whole = try PropertyListSerialization.data(fromPropertyList: ["size": 1], format: .xml, options: 0)
        let file = folder.appending(path: "a.plist"), kept = folder.appending(path: "b.plist")
        for place in [file, kept] { try whole.write(to: place) }
        let holder = try hold(file)
        PreferencesCopy(file: file, copy: kept).keep()
        CloseHandle(holder.handle)
        XCTAssertEqual(try Data(contentsOf: kept), whole)
    }

    func testARenewedSignInIsSavedWhenItsFileIsFree() throws {
        let store = WindowsConnectorCredentialStore(directory: folder)
        let id = Foundation.UUID()
        try store.save(ConnectorCredential(kind: .oauth, accessToken: "1", refreshToken: "a"), for: id)
        let file = folder.appending(path: id.uuidString)
        try hold(file, sharing: FILE_SHARE_READ).letGo(after: 0.05)
        try store.save(ConnectorCredential(kind: .oauth, accessToken: "2", refreshToken: "b"), for: id)
        XCTAssertEqual(try store.load(id)?.refreshToken, "b")
        try hold(file).letGo(after: 0.05)
        XCTAssertEqual(try store.load(id)?.refreshToken, "b")
        try hold(file).letGo(after: 0.05)
        try store.delete(id)
        XCTAssertEqual(names, [])
    }

    @MainActor
    func testAConnectorChangeWaitsUntilItsFileIsFree() throws {
        let file = folder.appending(path: "connectors.json")
        func record(_ name: String) throws -> ConnectorRecord {
            ConnectorRecord(name: name, slug: name, serverURL: try XCTUnwrap(URL(string: "https://example.test/\(name)")),
                            authorization: .oauth, status: .connected)
        }
        let first = try record("first"), second = try record("second")
        for sharing in [Int32(0), FILE_SHARE_READ] {
            try? FileManager.default.removeItem(at: file)
            let repository = FileConnectorRepository(fileURL: file, retryDelay: 60)
            repository.save([first])
            repository.saveGoogleAppClientID("client")
            repository.finishSaving()
            let holder = try hold(file, sharing: sharing)
            repository.save([first, second])
            repository.finishSaving()
            CloseHandle(holder.handle)
            repository.finishSaving()
            XCTAssertEqual(repository.load().map(\.name), ["first", "second"])
            XCTAssertEqual(repository.loadGoogleAppClientID(), "client")
        }
        let repository = FileConnectorRepository(fileURL: file, retryDelay: 0.1)
        let holder = try hold(file, sharing: FILE_SHARE_READ)
        repository.save([second])
        repository.finishSaving()
        CloseHandle(holder.handle)
        XCTAssertTrue(waits { repository.load().map(\.name) == ["second"] })
    }

    @MainActor
    private func comes(_ isDone: () -> Bool) async throws -> Bool {
        for _ in 0..<600 {
            if isDone() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @MainActor
    func testProjectsHeldAtTheStartComeBackWithTheirNames() async throws {
        let file = folder.appending(path: "projects.json"), repository = FileProjectRepository(fileURL: file)
        let first = Project(name: "하나", primaryRoot: folder.appending(path: "a"))
        repository.save(ProjectSnapshot(projects: [first], didImportFolderPreferences: true))
        StateFileWriter.shared.flush()
        let written = try Data(contentsOf: file), holder = try hold(file)
        let store = ProjectStore(repository: repository)
        store.importFolderPreferences(LegacyProjectFolderPreferences(), sessionWorkspaceURLs: [folder.appending(path: "a")])
        XCTAssertTrue(store.projects.isEmpty)
        store.ensureProject(forRoot: folder.appending(path: "a"))
        let second = store.ensureProject(forRoot: folder.appending(path: "b"))
        store.persistNow()
        StateFileWriter.shared.flush()
        CloseHandle(holder.handle)
        XCTAssertEqual(try Data(contentsOf: file), written)
        let isBack = try await comes { store.projects.map(\.id) == [first.id, second.id] }
        XCTAssertTrue(isBack)
        XCTAssertEqual(store.projects.first?.name, "하나")
        XCTAssertTrue(store.didImportFolderPreferences)
        store.persistNow()
        XCTAssertEqual(ProjectStore(repository: repository).projects.map(\.id), [first.id, second.id])
        XCTAssertFalse(names.contains { $0.contains("unreadable") })
    }

    @MainActor
    func testSchedulesHeldAtTheStartAreJoinedWithNewOnes() async throws {
        let file = folder.appending(path: "schedules.json"), repository = FileScheduledTaskRepository(fileURL: file)
        func schedule(_ name: String) -> ScheduledTask {
            ScheduledTask(name: name, prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                          destination: ScheduleDestination(harness: .codex))
        }
        repository.save(ScheduleSnapshot(schedules: [schedule("하나")]))
        StateFileWriter.shared.flush()
        let written = try Data(contentsOf: file), holder = try hold(file)
        let center = ScheduledTaskCenter(repository: repository)
        center.create(schedule("둘"))
        StateFileWriter.shared.flush()
        CloseHandle(holder.handle)
        XCTAssertEqual(try Data(contentsOf: file), written)
        let isBack = try await comes { center.schedules.map(\.name) == ["하나", "둘"] }
        XCTAssertTrue(isBack)
        StateFileWriter.shared.flush()
        XCTAssertEqual(ScheduledTaskCenter(repository: repository).schedules.map(\.name), ["하나", "둘"])
    }

    @MainActor
    func testTabsHeldAtTheStartAreLeftAsTheyAre() throws {
        let file = folder.appending(path: "splits.json"), repository = FileSplitRepository(fileURL: file)
        repository.save(SplitSnapshot(tabs: [.session(Foundation.UUID())]))
        StateFileWriter.shared.flush()
        let written = try Data(contentsOf: file), holder = try hold(file)
        let store = SplitStore(repository: repository)
        CloseHandle(holder.handle)
        store.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        store.persistNow()
        StateFileWriter.shared.flush()
        XCTAssertEqual(try Data(contentsOf: file), written)
    }

    @MainActor
    func testClosingAWindowLeavesTabsThatAreHeldAsTheyAre() throws {
        let file = folder.appending(path: "splits.json"), repository = FileSplitRepository(fileURL: file)
        repository.save(SplitSnapshot(tabs: [.session(Foundation.UUID())]))
        repository.window(2).save(SplitSnapshot(tabs: [.session(Foundation.UUID())]))
        StateFileWriter.shared.flush()
        let files = [file, folder.appending(path: "splits-2.json")], written = try files.map { try Data(contentsOf: $0) }
        let holder = try hold(files[1]), windows = SplitWindows(repository: repository)
        windows.openSaved()
        XCTAssertEqual(windows.stores.count, 2)
        CloseHandle(holder.handle)
        windows.close(windows.stores[0])
        _ = windows.open()
        windows.persistNow()
        StateFileWriter.shared.finish()
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, written)
    }

    @MainActor
    func testMailHeldAtTheStartIsJoinedWithWhatIsWrittenNow() async throws {
        let account = Foundation.UUID(), file = folder.appending(path: MailWritingStore.fileName)
        let earlier = MailComposition(accountID: account, subject: "하나"), later = MailComposition(accountID: account, subject: "둘")
        try JSONEncoder().encode([MailWriting(composition: earlier)]).write(to: file)
        let holder = try hold(file), store = MailWritingStore()
        store.restore(from: folder)
        store.keep(later)
        XCTAssertEqual(store.kept.map(\.composition), [later])
        CloseHandle(holder.handle)
        let isBack = try await comes { store.kept.map(\.composition) == [earlier, later] }
        XCTAssertTrue(isBack)
        StateFileWriter.shared.flush()
        let again = MailWritingStore()
        again.restore(from: folder)
        XCTAssertEqual(again.kept.map(\.composition), [earlier, later])
    }

    private struct Unreachable: ConnectorHTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
    }

    @MainActor
    func testConnectorsHeldAtTheStartAreJoinedWithNewOnes() async throws {
        let file = folder.appending(path: "connectors.json")
        func record(_ name: String) throws -> ConnectorRecord {
            ConnectorRecord(name: name, slug: name, serverURL: try XCTUnwrap(URL(string: "https://example.test/\(name)")),
                            authorization: .oauth, status: .connected)
        }
        let first = try record("first"), task = Foundation.UUID()
        let repository = FileConnectorRepository(fileURL: file)
        repository.save([first])
        repository.saveTaskChoices([task: [first.id]])
        repository.saveGoogleAppClientID("client")
        repository.finishSaving()
        let written = try Data(contentsOf: file), holder = try hold(file)
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: repository, credentials: InMemoryConnectorCredentialStore(), http: Unreachable(), userAgent: nil,
            sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
        XCTAssertTrue(center.cannotReadSavedSettings)
        let second = try await center.add(name: "first", serverURL: try XCTUnwrap(URL(string: "https://example.test/second")))
        center.finishSaving()
        CloseHandle(holder.handle)
        XCTAssertEqual(try Data(contentsOf: file), written)
        let isBack = try await comes { center.connectors.map(\.id) == [first.id, second.id] }
        XCTAssertTrue(isBack)
        XCTAssertFalse(center.cannotReadSavedSettings)
        XCTAssertEqual(Set(center.connectors.map(\.slug)).count, 2)
        center.finishSaving()
        XCTAssertEqual(repository.load().map(\.id), [first.id, second.id])
        XCTAssertEqual(repository.loadTaskChoices(), [task: [first.id]])
        XCTAssertEqual(repository.loadGoogleAppClientID(), "client")
    }

    @MainActor
    func testSavedPasswordsHeldAtTheStartAreJoinedWithNewOnes() async throws {
        let first = VaultItem(name: "하나", sites: ["one.test"], username: "a")
        let second = VaultItem(name: "둘", sites: ["two.test"], username: "b")
        FileVaultRepository(directory: folder).saveItems([first])
        StateFileWriter.shared.flush()
        let file = folder.appending(path: "items.json"), written = try Data(contentsOf: file), holder = try hold(file)
        let repository = FileVaultRepository(directory: folder)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appending(path: "vault").nativePath))
        let vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: repository, hmac: { _, _, _ in Data() }, isAllowedBuild: true,
            defaults: defaults))
        XCTAssertTrue(vault.items.isEmpty)
        try await vault.save(second, secret: VaultSecret(password: "made up"))
        StateFileWriter.shared.flush()
        CloseHandle(holder.handle)
        XCTAssertEqual(try Data(contentsOf: file), written)
        let isBack = try await comes { vault.items.map(\.id) == [first.id, second.id] }
        XCTAssertTrue(isBack)
        XCTAssertEqual(FileVaultRepository(directory: folder).loadItems().map(\.id), [first.id, second.id])
        XCTAssertFalse(names.contains { $0.contains("unreadable") })
    }

    @MainActor
    func testAddressesAndSiteChoicesHeldAtTheStartAreKept() throws {
        let addresses = folder.appending(path: "addresses.json"), sites = folder.appending(path: "sites.json")
        let earlier = BrowserAddressHistory(file: addresses)
        for address in ["https://one.test/", "https://two.test/"] { earlier.noteVisit(address, typed: true) }
        earlier.save(waiting: true)
        WebPageSiteChoices(file: sites).setPopups(allowed: true, from: "https://one.test/", profile: nil)
        StateFileWriter.shared.flush()
        let files = [addresses, sites], written = try files.map { try Data(contentsOf: $0) }
        let holders = try files.map { try hold($0) }
        let history = BrowserAddressHistory(file: addresses), choices = WebPageSiteChoices(file: sites)
        history.noteVisit("https://one.test/", typed: false)
        history.save(waiting: true)
        choices.setPopups(allowed: true, from: "https://two.test/", profile: nil)
        StateFileWriter.shared.flush()
        for holder in holders { CloseHandle(holder.handle) }
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, written)
        history.saveBeforeQuitting()
        choices.setPopups(allowed: true, from: "https://three.test/", profile: nil)
        StateFileWriter.shared.flush()
        let kept = BrowserAddressHistory(file: addresses).pages
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept["https://one.test/"]?.visitCount, 2)
        let again = WebPageSiteChoices(file: sites)
        for site in ["one", "two", "three"] { XCTAssertTrue(again.allowsPopups(from: "https://\(site).test/", profile: nil)) }
    }

    @MainActor
    func testDraftsForAnotherComputerHeldAtTheStartAreJoinedWithNewOnes() throws {
        let earlier = RemoteComposerDrafts()
        earlier.restore(from: folder)
        earlier.draft(for: "a").text = "하나"
        earlier.save()
        let holder = try hold(folder.appending(path: "drafts.json")), drafts = RemoteComposerDrafts()
        drafts.restore(from: folder)
        drafts.draft(for: "b").text = "둘"
        drafts.save()
        CloseHandle(holder.handle)
        drafts.save()
        XCTAssertEqual(drafts.draft(for: "a").text, "하나")
        let again = RemoteComposerDrafts()
        again.restore(from: folder)
        XCTAssertEqual(["a", "b"].map { again.draft(for: $0).text }, ["하나", "둘"])
        XCTAssertFalse(names.contains { $0.contains("unreadable") }, "a file that was read in the end is not set aside")
    }

    @MainActor
    func testOnlyAHeldFilesNoticeGoesOnceItIsRead() {
        let failures = StateFileFailures(), file = folder.appending(path: "state.json")
        failures.isOn = true
        failures.noteUnreadable(file, isHeld: true)
        failures.noteReadable(file)
        XCTAssertNil(failures.notice)
        failures.noteUnreadable(file, isHeld: true)
        failures.noteUnreadable(file)
        failures.noteReadable(file)
        XCTAssertEqual(failures.unreadable, [file], "what was set aside stays told")
    }

    @MainActor
    func testVisitsJoinedLaterKeepTheNewestDay() throws {
        let addresses = folder.appending(path: "addresses.json"), today = Date(), site = "https://one.test/"
        let earlier = BrowserAddressHistory(file: addresses, now: { today })
        earlier.noteVisit(site, typed: true)
        earlier.save(waiting: true)
        let holder = try hold(addresses), old = today.addingTimeInterval(-30 * 86_400)
        let history = BrowserAddressHistory(file: addresses, now: { old })
        history.noteVisit(site, typed: false)
        CloseHandle(holder.handle)
        history.save(waiting: true)
        let page = try XCTUnwrap(history.pages[site])
        XCTAssertEqual(page.lastVisit.timeIntervalSince(today), 0, accuracy: 1)
        XCTAssertEqual(page.visits.map(\.typed), [true, false])
    }

    @MainActor
    func testFileDraftsForAnotherComputerSurviveAPanelOpenedWhileTheyWereHeld() throws {
        func draft(_ text: String) -> WorkspaceFileDraft {
            WorkspaceFileDraft(text: text, originalText: "", digest: "", encoding: .utf8)
        }
        func files() -> RemoteHostFiles { RemoteHostFiles(hostID: "mac", temporaryFolder: folder, hostFolder: folder) }
        let earlier = files()
        earlier.keep(WorkspaceFilePreferences(drafts: ["a.txt": draft("하나")]), for: "task")
        earlier.savePanels()
        StateFileWriter.shared.flush()
        let holder = try hold(folder.appending(path: "files.json")), later = files()
        later.keep(WorkspaceFilePreferences(selectedPath: "b.txt"), for: "task")
        CloseHandle(holder.handle)
        later.keep(WorkspaceFilePreferences(drafts: ["c.txt": draft("셋")]), for: "other")
        later.savePanels()
        later.keep(WorkspaceFilePreferences(selectedPath: "b.txt", drafts: ["b.txt": draft("둘")]), for: "task")
        later.savePanels()
        StateFileWriter.shared.flush()
        let again = files()
        XCTAssertEqual(again.panel(for: "task").drafts?.mapValues(\.text), ["a.txt": "하나", "b.txt": "둘"])
        XCTAssertEqual(again.panel(for: "other").drafts?.mapValues(\.text), ["c.txt": "셋"])
    }

    func testTheLastSettingsAreWrittenWhenTheirFileIsFreeAgain() throws {
        let earlier = try XCTUnwrap(UserDefaults(suiteName: folder.appending(path: "earlier").nativePath))
        let opened = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: earlier) as? WindowsPreferences)
        opened.set("light", forKey: "theme")
        XCTAssertTrue(opened.writeNow())
        let plist = folder.appending(path: "\(WindowsPreferences.fileName).plist")
        opened.set("dark", forKey: "theme")
        try hold(plist, sharing: FILE_SHARE_READ).letGo(after: 0.05)
        XCTAssertTrue(opened.writeNow())
        let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        XCTAssertEqual(saved?["theme"] as? String, "dark")
    }

    func testALogThatIsBeingReadIsNotStartedAnew() throws {
        let log = try file("tasks.log", "하나\n")
        try hold(log).letGo(after: 0.05)
        TaskCoordinationLog.append(Data("둘\n".utf8), to: log)
        XCTAssertEqual(try words(log), "하나\n둘\n")
    }

    func testTheRemoteLogIsCutWhileTheAppWritesIt() throws {
        let audit = RemoteAuditLog(fileURL: folder.appending(path: "audit.log"), keptLines: 4)
        for number in 0..<20 {
            audit.record(device: "d", type: String(repeating: "x", count: 200), task: "\(number)", result: "ok")
        }
        let entries = audit.entries()
        XCTAssertLessThan(entries.count, 12)
        XCTAssertEqual(entries.last?.task, "19")
    }

    func testPairedComputersStayWhenTheirListCannotBeRead() throws {
        let file = folder.appending(path: "hosts.json")
        RemoteHostStore(fileURL: file).save(RemoteSavedHost(id: "a", name: "하나", hostKey: Data(count: 32), direct: []))
        try hold(file).letGo(after: 0.05)
        let waited = RemoteHostStore(fileURL: file)
        XCTAssertEqual(waited.all().map(\.id), ["a"])
        XCTAssertFalse(waited.isUnreadable)
        let holder = try hold(file)
        let store = RemoteHostStore(fileURL: file)
        XCTAssertTrue(store.isUnreadable)
        CloseHandle(holder.handle)
        store.save(RemoteSavedHost(id: "b", name: "둘", hostKey: Data(count: 32), direct: []))
        XCTAssertTrue(names.contains { $0.hasPrefix("hosts-unreadable-") })
    }

    func testARefusedPermissionStaysRefusedWhenItsNoteCannotBeRead() async throws {
        let devices = folder.appending(path: "devices.json"), note = try file("permission-denials.json", "{}")
        let phone = RemoteDevice(id: "p", name: "전화", publicKey: "k", createdAt: .now,
                                 permissions: RemoteDevicePermissions(terminal: true))
        let encoded = try JSONEncoder.remoteDates.encode(["devices": [phone]])
        try encoded.write(to: devices)
        let holder = try hold(note)
        let store = RemoteDeviceStore(fileURL: devices)
        CloseHandle(holder.handle)
        let known = await store.all()
        XCTAssertEqual(known.map(\.id), ["p"])
        XCTAssertEqual(known.first?.permissions?.terminal, false)
    }

    private func waits(for isDone: () -> Bool) -> Bool {
        for _ in 0..<600 {
            if isDone() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }
}
