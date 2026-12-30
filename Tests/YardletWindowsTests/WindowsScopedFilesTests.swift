import Foundation
import WinSDK
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class WindowsScopedFilesTests: XCTestCase {
    private static let sessionID = "8F7C2A51-3E0B-4C47-9C2D-6A1B0E4F9D33"
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-windows-tests-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testReadsBeneathTheRootAndRefusesLinks() throws {
        let root = folder.appending(path: "projects", directoryHint: .isDirectory)
        let project = root.appending(path: "C--work-app", directoryHint: .isDirectory)
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("first\nsecond\n".utf8).write(to: project.appending(path: "session.jsonl"))
        try Data("secret\n".utf8).write(to: outside.appending(path: "session.jsonl"))
        try makeLink(root.appending(path: "junction"), to: outside, "/J")
        try makeLink(root.appending(path: "folder-link"), to: outside, "/D")
        try makeLink(project.appending(path: "file-link.jsonl"), to: outside.appending(path: "session.jsonl"), nil)

        let files = ScopedFiles(root: root)
        XCTAssertEqual(Set(try files.names([], limit: 10)), ["C--work-app", "junction", "folder-link"])
        XCTAssertEqual(try files.directories([], limit: 10), ["C--work-app"])
        XCTAssertEqual(Set(try files.names(["C--work-app"], limit: 10)), ["session.jsonl", "file-link.jsonl"])
        XCTAssertThrowsError(try files.names([], limit: 2))
        XCTAssertTrue(files.isDirectory([]))
        XCTAssertTrue(files.isDirectory(["C--work-app"]))
        XCTAssertFalse(files.isRegularFile(["C--work-app"]))
        XCTAssertTrue(files.isRegularFile(["C--work-app", "session.jsonl"]))
        XCTAssertFalse(files.isDirectory(["C--work-app", "session.jsonl"]))
        XCTAssertEqual(try files.data(["C--work-app", "session.jsonl"], maximumBytes: 100, tail: false)?.data,
                       Data("first\nsecond\n".utf8))
        XCTAssertNil(try files.data(["C--work-app", "session.jsonl"], maximumBytes: 8, tail: false))
        let tail = try XCTUnwrap(try files.data(["C--work-app", "session.jsonl"], maximumBytes: 8, tail: true))
        XCTAssertEqual(tail.data, Data("second\n".utf8))
        XCTAssertTrue(tail.truncated)

        let file = try XCTUnwrap(files.openRegularFile(["C--work-app", "session.jsonl"]))
        XCTAssertEqual(file.size, 13)
        let lines = try file.lines(from: 3, to: 13)
        XCTAssertEqual(lines.data, Data("second\n".utf8))
        XCTAssertEqual(lines.start, 6)
        XCTAssertEqual(files.openRegularFile(["C--work-app", "session.jsonl"])?.identity, file.identity)

        for link in [["junction"], ["folder-link"]] {
            XCTAssertFalse(files.isDirectory(link), "\(link)")
            XCTAssertEqual(try files.names(link, limit: 10), [], "\(link)")
            XCTAssertFalse(files.isRegularFile(link + ["session.jsonl"]), "\(link)")
            XCTAssertNil(files.openRegularFile(link + ["session.jsonl"]), "\(link)")
            XCTAssertNil(try files.data(link + ["session.jsonl"], maximumBytes: 100, tail: true), "\(link)")
        }
        XCTAssertFalse(files.isRegularFile(["C--work-app", "file-link.jsonl"]))
        XCTAssertNil(files.openRegularFile(["C--work-app", "file-link.jsonl"]))
        for name in ["", ".", "..", #"..\outside"#, "../outside", "session.jsonl:stream", "C:", "*.jsonl"] {
            XCTAssertFalse(files.isRegularFile(["C--work-app", name]), name)
            XCTAssertFalse(files.isDirectory([name]), name)
        }

        let linkedRoot = folder.appending(path: "linked-projects", directoryHint: .isDirectory)
        try makeLink(linkedRoot, to: root, "/J")
        XCTAssertEqual(ScopedFiles(root: linkedRoot).openRegularFile(["C--work-app", "session.jsonl"])?.identity,
                       file.identity)
    }

    func testAFileToRestoreIsFoundThroughTheFolderAsItWasChosen() throws {
        let place = folder.appending(path: "place", directoryHint: .isDirectory)
        let chosen = folder.appending(path: "chosen", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: place.appending(path: "App.swift"))
        try Data("secret".utf8).write(to: folder.appending(path: "outside.swift"))
        try makeLink(chosen, to: place, "/J")
        let session = SessionRecord(harness: .claudeCode, workspaceURL: chosen,
                                    runtimeExecutableURL: URL(filePath: #"C:\claude.exe"#), title: "")
        let paths = [chosen, place.resolvingSymlinksInPath()].map { $0.appending(path: "App.swift").nativePath } + ["App.swift"]
        let found = try ClaudeSubagentTranscriptReader.fileFingerprints(paths + ["gone.swift"], in: session)
        XCTAssertEqual(paths.map { found[$0] }, Array(repeating: WorkspaceFileReplacement.digest(Data("a".utf8)), count: 3))
        XCTAssertEqual(found["gone.swift"], "missing")
        for path in ["../outside.swift", chosen.nativePath + #"\..\outside.swift"#, folder.nativePath + #"\outside.swift"#] {
            XCTAssertThrowsError(try ClaudeSubagentTranscriptReader.fileFingerprints([path], in: session), path)
        }
    }

    func testOnlyAFileThatIsNotThereIsMissing() throws {
        let place = folder.appending(path: "place", directoryHint: .isDirectory)
        for name in ["Folder", "many"] {
            try FileManager.default.createDirectory(at: place.appending(path: name), withIntermediateDirectories: true)
        }
        try Data("a".utf8).write(to: place.appending(path: "App.swift"))
        try makeLink(place.appending(path: "Linked"), to: place.appending(path: "Folder"), "/J")
        let session = SessionRecord(harness: .claudeCode, workspaceURL: place,
                                    runtimeExecutableURL: URL(filePath: #"C:\claude.exe"#), title: "")
        let gone = ["gone.swift", "folder/gone.swift", "gone/deeper/gone.swift"]
        XCTAssertEqual(try ClaudeSubagentTranscriptReader.fileFingerprints(gone, in: session),
                       Dictionary(uniqueKeysWithValues: gone.map { ($0, "missing") }))
        for path in ["Folder", "FOLDER", "linked", "LINKED/gone.swift", "app.swift/gone.swift"] {
            XCTAssertThrowsError(try ClaudeSubagentTranscriptReader.fileFingerprints([path], in: session), path)
        }
        for index in 0..<4_200 {
            try Data().write(to: place.appending(path: "many/\(index).txt"))
        }
        XCTAssertEqual(try ClaudeSubagentTranscriptReader.fileFingerprints(["many/gone.txt"], in: session),
                       ["many/gone.txt": "missing"])
    }

    func testAnOpenFileLetsClaudeAppendAndRemove() throws {
        let root = folder.appending(path: "projects", directoryHint: .isDirectory)
        let project = root.appending(path: "C--work-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let url = project.appending(path: "session.jsonl")
        try Data("first\n".utf8).write(to: url)
        let file = try XCTUnwrap(ScopedFiles(root: root).openRegularFile(["C--work-app", "session.jsonl"]))

        let writer = try FileHandle(forWritingTo: url)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("second\n".utf8))
        try writer.close()
        XCTAssertEqual(try file.read(100, at: 0), Data("first\nsecond\n".utf8))
        try FileManager.default.removeItem(at: url)
    }

    func testAClaudeConversationReadsBackToItsFirstTurn() throws {
        let config = folder.appending(path: "config", directoryHint: .isDirectory)
        let project = config.appending(path: "projects/C--work-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        var data = Data()
        var parent: String?
        for index in 1...40 {
            for record in [Self.user("Request \(index)", uuid: "u-\(index)", parent: parent),
                           Self.assistant("Answer \(index). " + String(repeating: "Words of the answer. ", count: 60),
                                          uuid: "a-\(index)", parent: "u-\(index)")] {
                data.append(try JSONEncoder().encode(JSONValue.object(record)))
                data.append(10)
            }
            parent = "a-\(index)"
        }
        try data.write(to: project.appending(path: "\(Self.sessionID).jsonl"))

        let reader = ClaudeSubagentTranscriptReader(configDirectory: config)
        XCTAssertEqual(Self.requests(try XCTUnwrap(reader.readConversation(sessionID: Self.sessionID)).entries),
                       Array(1...40))
        var read = try XCTUnwrap(reader.readNewest(sessionID: Self.sessionID, bytes: 8_192))
        XCTAssertTrue(read.window.hasEarlierRecords)
        var shown = read.entries
        while read.window.hasEarlierRecords {
            read = try XCTUnwrap(reader.readEarlier(read.window, bytes: ClaudeTranscriptTail.budget(after: read.window.bytes)))
            shown = read.applied(to: shown)
        }
        XCTAssertEqual(Self.requests(shown), Array(1...40))

        let newest = try XCTUnwrap(reader.readNewest(sessionID: Self.sessionID, bytes: 8_192))
        let first = try XCTUnwrap(shown.first).id.uuidString, last = try XCTUnwrap(newest.entries.last).id.uuidString
        XCTAssertTrue(newest.replaces(read.window.bytes, keeping: []))
        XCTAssertTrue(newest.replaces(read.window.bytes, keeping: [last, "\(last)#part2"]))
        XCTAssertFalse(newest.replaces(read.window.bytes, keeping: [last, first]))
        XCTAssertFalse(newest.replaces(read.window.bytes, keeping: [""]))
        XCTAssertFalse(newest.replaces(newest.window.bytes, keeping: []))
    }

    func testTheJobsOfAConversationComeFromItsActiveChainAlone() throws {
        let config = folder.appending(path: "config", directoryHint: .isDirectory)
        let project = config.appending(path: "projects/C--work-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        func job(_ call: String, parent: String) -> [[String: JSONValue]] {
            var asked = Self.assistant("", uuid: "a-\(call)", parent: parent)
            asked["timestamp"] = .string("2026-01-05T09:00:00.000Z")
            asked["message"] = .object(["role": .string("assistant"), "content": .array([.object([
                "type": .string("tool_use"), "id": .string(call), "name": .string("CronCreate"),
                "input": .object(["cron": .string("0 9 * * *"), "prompt": .string("Look at \(call)")])])])])
            var made = Self.user("", uuid: "r-\(call)", parent: "a-\(call)")
            made["message"] = .object(["role": .string("user"), "content": .array([.object([
                "type": .string("tool_result"), "tool_use_id": .string(call), "content": .string("Scheduled.")])])])
            made["toolUseResult"] = .object(["id": .string("job-\(call)"), "humanSchedule": .string("Every day"),
                                             "recurring": .bool(true)])
            return [asked, made]
        }
        var records = [Self.user("Look every day", uuid: "u-0", parent: nil)]
        records += job("left", parent: "u-0") + job("kept", parent: "u-0")
        var parent = "r-kept"
        for index in 1...20 {
            records.append(Self.user("Request \(index)", uuid: "u-\(index)", parent: parent))
            records.append(Self.assistant("Answer \(index).", uuid: "a-\(index)", parent: "u-\(index)"))
            parent = "a-\(index)"
        }
        var data = Data()
        for record in records { data.append(try JSONEncoder().encode(JSONValue.object(record)) + Data([10])) }
        try data.write(to: project.appending(path: "\(Self.sessionID).jsonl"))

        let read = try ClaudeSubagentTranscriptReader(configDirectory: config).recordsNamingSessionJobs(sessionID: Self.sessionID)
        XCTAssertEqual(read.compactMap { $0["uuid"]?.stringValue }, ["a-kept", "r-kept"])
        let now = try XCTUnwrap(ClaudeSubagentTranscriptReader.timestamp("2026-01-06T12:00:00.000Z"))
        XCTAssertEqual(ClaudeSessionJobs.broughtBack(from: read, now: now).map(\.id), ["job-kept"])
    }

    func testSavesAReviewedFileAndRefusesLinks() throws {
        let root = folder.appending(path: "work", directoryHint: .isDirectory)
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = Data("secret\n".utf8)
        try secret.write(to: outside.appending(path: "App.swift"))
        try makeLink(root.appending(path: "junction"), to: outside, "/J")
        try makeLink(root.appending(path: "folder-link"), to: outside, "/D")
        try makeLink(sources.appending(path: "Link.swift"), to: outside.appending(path: "App.swift"), nil)
        for path in ["junction/App.swift", "folder-link/App.swift", "Sources/Link.swift", #"junction\App.swift"#,
                     "../outside/App.swift", #"Sources\..\..\outside\App.swift"#] {
            XCTAssertThrowsError(try Self.save(path, in: root, "changed\n", over: secret), path)
        }
        for path in ["junction/App.swift", "folder-link/App.swift", "Sources/Link.swift"] {
            XCTAssertEqual(try Data(contentsOf: root.appending(path: path)), secret, path)
        }

        let file = sources.appending(path: "App.swift")
        let reviewed = Data("let a = 1\n".utf8)
        try reviewed.write(to: file)
        let keptAttributes = DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)
        XCTAssertTrue(PathRules.windows.nativePath(of: file).withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, keptAttributes)
        })
        try accessList(file, change: ["/grant", "*S-1-5-19:(R)"])
        let ownList = try accessList(file)
        XCTAssertTrue(ownList.contains("LOCAL SERVICE"), ownList)
        let fresh = sources.appending(path: "New.swift")
        try Data().write(to: fresh)
        let freshList = try accessList(fresh)
        XCTAssertFalse(freshList.contains("LOCAL SERVICE"), freshList)
        try FileManager.default.removeItem(at: fresh)
        let created: UInt64 = 132_223_104_000_000_000, written: UInt64 = 132_539_328_000_000_000
        try Self.setTimes(file, created: created, written: written)

        XCTAssertThrowsError(try Self.save("Sources/App.swift", in: root, "let a = 2\n", over: Data("let a = 0\n".utf8))) {
            XCTAssertEqual($0 as? WorkspaceFileError, .changedOnDisk)
        }
        XCTAssertThrowsError(try WorkspaceFileReplacement.replace(
            path: "Sources/App.swift", in: root, with: Data("let a = 2\n".utf8),
            expectedDigest: WorkspaceFileReplacement.digest(reviewed), maximumBytes: 1_000) { throw CancellationError() })
        XCTAssertEqual(try Data(contentsOf: file), reviewed)

        try Self.save("Sources/App.swift", in: root, "let a = 2\n", over: reviewed)
        XCTAssertEqual(try Data(contentsOf: file), Data("let a = 2\n".utf8))
        let saved = try XCTUnwrap(Self.information(file))
        XCTAssertEqual(saved.dwFileAttributes & keptAttributes, keptAttributes)
        XCTAssertEqual(Self.ticks(saved.ftCreationTime), created, "The file keeps its creation time")
        XCTAssertGreaterThan(Self.ticks(saved.ftLastWriteTime), written, "The file is modified now")
        XCTAssertEqual(try accessList(file), ownList)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: sources.path(percentEncoded: false))),
                       ["App.swift", "Link.swift"])
    }

    func testOnlyAReparsePointThatLeadsElsewhereIsALink() {
        let reparse = DWORD(FILE_ATTRIBUTE_REPARSE_POINT) | DWORD(FILE_ATTRIBUTE_ARCHIVE)
        for tag: DWORD in [0xA000_0003, 0xA000_000C, 0xA000_001D] { XCTAssertTrue(WindowsScopedFolder.isLink(reparse, tag: tag)) }
        for tag: DWORD in [0x9000_001A, 0x9000_601A, 0x8000_0013] { XCTAssertFalse(WindowsScopedFolder.isLink(reparse, tag: tag)) }
        XCTAssertFalse(WindowsScopedFolder.isLink(DWORD(FILE_ATTRIBUTE_ARCHIVE), tag: 0xA000_0003))
    }

    func testASaveWhileAnotherProgramHasTheFileOpen() throws {
        let root = folder.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "notes.txt")
        try Data("first\n".utf8).write(to: file)

        let reader = try XCTUnwrap(Self.open(file, access: DWORD(GENERIC_READ),
                                             sharing: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)))
        try Self.save("notes.txt", in: root, "second\n", over: Data("first\n".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("second\n".utf8))
        XCTAssertEqual(Self.read(reader), Data("first\n".utf8))
        CloseHandle(reader)

        for (access, sharing) in [(DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ)),
                                  (DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE))] {
            let other = try XCTUnwrap(Self.open(file, access: access, sharing: sharing))
            XCTAssertThrowsError(try Self.save("notes.txt", in: root, "third\n", over: Data("second\n".utf8)),
                                 "access \(access), sharing \(sharing)")
            CloseHandle(other)
            XCTAssertEqual(try Data(contentsOf: file), Data("second\n".utf8))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)), ["notes.txt"])
    }

    private static func save(_ path: String, in root: URL, _ text: String, over reviewed: Data) throws {
        try WorkspaceFileReplacement.replace(path: path, in: root, with: Data(text.utf8),
                                             expectedDigest: WorkspaceFileReplacement.digest(reviewed), maximumBytes: 1_000)
    }

    private static func information(_ url: URL) -> BY_HANDLE_FILE_INFORMATION? {
        guard let item = ScopedFiles.open(PathRules.windows.nativePath(of: url), directory: false, asItself: true,
                                          access: DWORD(FILE_READ_ATTRIBUTES)) else { return nil }
        CloseHandle(item.handle)
        return item.information
    }

    private static func ticks(_ time: FILETIME) -> UInt64 { UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime) }

    private static func setTimes(_ url: URL, created: UInt64, written: UInt64) throws {
        let handle = try XCTUnwrap(Self.open(url, access: DWORD(FILE_WRITE_ATTRIBUTES),
                                             sharing: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)))
        defer { CloseHandle(handle) }
        var creation = FILETIME(dwLowDateTime: DWORD(truncatingIfNeeded: created), dwHighDateTime: DWORD(created >> 32))
        var lastWrite = FILETIME(dwLowDateTime: DWORD(truncatingIfNeeded: written), dwHighDateTime: DWORD(written >> 32))
        XCTAssertTrue(SetFileTime(handle, &creation, nil, &lastWrite))
    }

    private static func open(_ url: URL, access: DWORD, sharing: DWORD) -> HANDLE? {
        let handle = PathRules.windows.nativePath(of: url).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, sharing, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    private static func read(_ handle: HANDLE) -> Data {
        var buffer = [UInt8](repeating: 0, count: 100)
        var count: DWORD = 0
        guard ReadFile(handle, &buffer, DWORD(buffer.count), &count, nil) else { return Data() }
        return Data(buffer.prefix(Int(count)))
    }

    @discardableResult
    private func accessList(_ url: URL, change: [String] = []) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
                                    + #"\System32\icacls.exe"#)
        process.arguments = [PathRules.windows.nativePath(of: url)] + change
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "icacls \(change)")
        return String(decoding: data.filter { $0 != 0 }, as: UTF8.self)
    }

    private func makeLink(_ link: URL, to target: URL, _ kind: String?) throws {
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/c", "mklink"] + (kind.map { [$0] } ?? [])
            + [PathRules.windows.nativePath(of: link), PathRules.windows.nativePath(of: target)]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "mklink \(kind ?? "") \(link.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path(percentEncoded: false)), link.lastPathComponent)
    }

    private static func user(_ text: String, uuid: String, parent: String?) -> [String: JSONValue] {
        ["type": .string("user"), "uuid": .string(uuid), "parentUuid": parent.map(JSONValue.string) ?? .null,
         "sessionId": .string(sessionID), "isSidechain": .bool(false),
         "message": .object(["role": .string("user"), "content": .string(text)])]
    }

    private static func assistant(_ text: String, uuid: String, parent: String) -> [String: JSONValue] {
        ["type": .string("assistant"), "uuid": .string(uuid), "parentUuid": .string(parent),
         "sessionId": .string(sessionID),
         "message": .object(["id": .string("m-\(uuid)"), "role": .string("assistant"),
                             "content": .array([.object(["type": .string("text"), "text": .string(text)])])])]
    }

    private static func requests(_ entries: [TranscriptEntry]) -> [Int] {
        entries.compactMap { entry in
            guard case let .user(text, _) = entry.content, text.hasPrefix("Request ") else { return nil }
            return Int(text.dropFirst("Request ".count))
        }
    }
}
