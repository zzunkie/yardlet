import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class RewindTestFolder: @unchecked Sendable {
    let folder: URL
    let repo: URL
    let store: RewindSnapshotStore
    let task = Foundation.UUID()
    private let lock = NSLock()
    private var held: [HANDLE] = []

    init(_ files: [String: String]) throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-되감기-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        repo = folder.appending(path: "가게 앱", directoryHint: .isDirectory)
        store = RewindSnapshotStore(directory: folder.appending(path: "store", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git("init", "-q")
        try git("config", "core.longpaths", "true")
        for (path, text) in files { try write(text, path) }
        try git("add", "--all")
    }

    func remove() {
        letGo()
        try? FileManager.default.removeItem(at: folder)
    }

    func engine(willWrite: @escaping @Sendable (String) -> Void = { _ in }) -> TurnSnapshotEngine {
        TurnSnapshotEngine(store: store, willWrite: willWrite)
    }

    func url(_ path: String) -> URL { repo.appending(path: path, directoryHint: .notDirectory) }

    func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }

    func read(_ path: String) -> String? { (try? Data(contentsOf: url(path))).map { String(decoding: $0, as: UTF8.self) } }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: repo.nativePath).filter { $0 != ".git" }.sorted()
    }

    func blob(_ digest: String) -> URL { store.directory.appending(path: "blobs/\(digest.prefix(2))/\(digest)") }

    func hold(_ path: String, sharing: Int32 = 0) { hold(url(path), sharing: sharing) }

    func hold(_ file: URL, sharing: Int32 = 0) {
        let handle = wide(file) { CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), 0, nil) }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("\(file.lastPathComponent) can't be held: \(GetLastError())") }
        lock.withLock { held.append(handle) }
    }

    func letGo() {
        lock.withLock {
            held.forEach { CloseHandle($0) }
            held = []
        }
    }

    func marks(_ path: String) -> DWORD { wide(url(path)) { GetFileAttributesW($0) } }

    func mark(_ path: String, _ marks: Int32) { XCTAssertTrue(wide(url(path)) { SetFileAttributesW($0, DWORD(marks)) }) }

    func copyKeepingTime(_ path: String, to other: String) {
        XCTAssertTrue(wide(url(path)) { source in wide(url(other)) { CopyFileW(source, $0, true) } })
    }

    func turn(_ engine: TurnSnapshotEngine, whileStarting held: () -> Void = {},
              _ change: () throws -> Void) async throws -> TurnSnapshotRecord {
        let id = Foundation.UUID()
        held()
        await engine.begin(turnID: id, taskID: task, workspace: repo, messageID: nil, startedAt: Date())
        let deadline = ContinuousClock.now + .seconds(30)
        while await !engine.isCaptureReady(turnID: id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        letGo()
        try change()
        let finished = await engine.finish(turnID: id)
        let record = try XCTUnwrap(finished)
        XCTAssertNil(record.ineligibility)
        return record
    }

    func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = arguments
        process.currentDirectoryURL = repo
        process.environment = ProcessInfo.processInfo.environment
            .merging(["GIT_CONFIG_GLOBAL": "NUL", "GIT_CONFIG_NOSYSTEM": "1"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }

    private func wide<Value>(_ url: URL, _ body: (UnsafePointer<WCHAR>) -> Value) -> Value {
        WindowsFileOpening.extended(url.nativePath).withCString(encodedAs: UTF16.self, body)
    }
}
