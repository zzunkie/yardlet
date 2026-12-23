import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPersonalAgentTests: XCTestCase {
    func testAWidePictureIsDrawnSmallerInItsOwnFormat() async throws {
        let picture = Self.bitmap(width: 3000, height: 1200)
        let drawn = await PersonalAgentImagePreparation.redraw(picture, as: .png, side: 2048)
        let png = try XCTUnwrap(drawn)
        XCTAssertEqual(ImageFileKind(head: png), .png)
        let size = await PersonalAgentImagePreparation.uprightSize(png)
        XCTAssertEqual(size?.width, 2048)
        XCTAssertEqual(size?.height, 819)
    }

    func testAPictureKeepsItsSizeWhenOnlyItsFormatChanges() async throws {
        let drawn = await PersonalAgentImagePreparation.redraw(Self.bitmap(width: 40, height: 30), as: .jpeg, side: nil)
        let jpeg = try XCTUnwrap(drawn)
        XCTAssertEqual(ImageFileKind(head: jpeg), .jpeg)
        let size = await PersonalAgentImagePreparation.uprightSize(jpeg)
        XCTAssertEqual(size?.width, 40)
        XCTAssertEqual(size?.height, 30)
    }

    func testFilesThatNeedNoWorkGoAsTheyAre() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appending(path: "notes.txt")
        try Data("one".utf8).write(to: note)
        let same = try await PersonalAgentImagePreparation.live.prepare(note, name: "notes.txt", mimeType: "text/plain")
        XCTAssertEqual(same.data, Data("one".utf8))
        XCTAssertEqual([same.name, same.mimeType], ["notes.txt", "text/plain"])
        let broken = folder.appending(path: "photo.heic")
        try Data("not a picture".utf8).write(to: broken)
        do {
            _ = try await PersonalAgentImagePreparation.live.prepare(broken, name: "photo.heic", mimeType: "image/heic")
            XCTFail("A photo that can't be read is not sent as a JPEG")
        } catch {
            XCTAssertEqual(error as? PersonalAgentFailure, .filePreparation)
        }
    }

    func testWhichPicturesAreDrawnAgain() {
        XCTAssertTrue(PersonalAgentPictureRules.becomesJPEG(name: "IMG_1.HEIC", mimeType: "application/octet-stream"))
        XCTAssertFalse(PersonalAgentPictureRules.becomesJPEG(name: "a.png", mimeType: "image/png"))
        XCTAssertEqual(PersonalAgentPictureRules.jpegName(of: "IMG_1.HEIC"), "IMG_1.jpg")
        XCTAssertNil(PersonalAgentPictureRules.redrawnSide(width: 2048, height: 900, byteCount: 1024))
        XCTAssertEqual(PersonalAgentPictureRules.redrawnSide(width: 900, height: 4000, byteCount: 1024), 2048)
        XCTAssertEqual(PersonalAgentPictureRules.redrawnSide(width: 900, height: 400, byteCount: 2 * 1024 * 1024), 900)
    }

    func testWhatIsKeptComesBackAndForgettingLeavesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = PersonalAgentCacheFiles(directory: root.appending(path: "agents", directoryHint: .isDirectory))
        let id = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "agent", roomID: "room/1")
        var agent = PersonalAgent(id: id, name: "Dot", rootThreadID: nil, isPaused: false, isPrimary: true)
        agent.avatar = .init(location: "https://example.com/a.png", version: "v1")
        await files.saveList([agent], accountID: "account", userID: "person", source: "home")
        let message = PersonalAgentMessage(id: "m1", author: .agent, text: "Hello", createdAt: nil, isDeleted: false, attachments: [])
        await files.saveRoom(.init(messages: [message], lifecycle: nil), of: id)
        await files.saveAvatar(Data([1, 2, 3]), of: agent)
        let kept = await files.reading(source: "home")
        XCTAssertEqual(kept?.agents.map(\.name), ["Dot"])
        XCTAssertEqual(kept?.rooms["room/1"]?.messages.map(\.text), ["Hello"])
        XCTAssertEqual(kept?.avatars.count, 1)
        await files.forget(source: "home")
        let gone = await files.reading(source: "home")
        XCTAssertNil(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.nativePath))
    }

    func testAnAnsweredRequestIsAnsweredOnceAcrossCopiesOfTheApp() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = DotsResponseJournalFiles(directory: directory), second = DotsResponseJournalFiles(directory: directory)
        let key = Self.responseKey("request")
        XCTAssertNil(try first.record(for: key))
        XCTAssertTrue(try first.claim(key))
        XCTAssertFalse(try second.claim(key))
        XCTAssertEqual(try second.record(for: key), .claimed)
        try second.release(key)
        XCTAssertTrue(try first.claim(key))
        XCTAssertThrowsError(try first.release(Self.responseKey("other")))
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
        XCTAssertFalse(left.contains { $0.hasSuffix(".tmp") })
    }

    private static func responseKey(_ request: String) -> DotsResponseKey {
        DotsResponseKey(accountID: "a", userID: "u", roomID: "r", threadID: "t", turnID: nil, requestID: request)
    }

    private static func bitmap(width: Int, height: Int) -> Data {
        let row = (width * 3 + 3) / 4 * 4, size = 54 + row * height
        var data = Data("BM".utf8)
        func append(_ value: Int, bytes: Int) { for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * index))) } }
        append(size, bytes: 4); append(0, bytes: 4); append(54, bytes: 4); append(40, bytes: 4)
        append(width, bytes: 4); append(height, bytes: 4); append(1, bytes: 2); append(24, bytes: 2)
        append(0, bytes: 24)
        data.append(Data(repeating: 0x80, count: row * height))
        return data
    }
}
