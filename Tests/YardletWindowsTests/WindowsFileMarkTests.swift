import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileMarkTests: XCTestCase {
    private let mark = Data([0xEF, 0xBB, 0xBF])
    private var folder = URL.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-mark-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testAMarkedFileBeginsWithItsFirstLetterAndKeepsItsMark() throws {
        let file = folder.appending(path: "notes.txt")
        try (mark + Data("가나\r\ntwo\r\n".utf8)).write(to: file)
        let document = try WorkspaceFileService.read(.init(relativePath: "notes.txt"), in: folder)
        XCTAssertEqual(Array(document.text.utf8), Array("가나\r\ntwo\r\n".utf8))
        XCTAssertEqual(document.encoding, .utf8WithMark)
        XCTAssertTrue(document.isEditable)
        XCTAssertNotNil(EditableFileText(document.text))
        let digest = try XCTUnwrap(document.sourceDigest)
        XCTAssertEqual(digest, WorkspaceFileService.digest(try Data(contentsOf: file)))
        let saved = try WorkspaceFileService.save(path: "notes.txt", text: "다\r\n", expectedDigest: digest, encoding: document.encoding,
                                                  in: folder)
        XCTAssertEqual(try Data(contentsOf: file), mark + Data("다\r\n".utf8))
        XCTAssertEqual(saved.encoding, .utf8WithMark)
        XCTAssertEqual(saved.text, "다\r\n")
    }

    func testFilesWithoutAMarkStayWithoutOne() throws {
        for (name, data) in [("plain.txt", Data("가".utf8)), ("empty.txt", Data()), ("short.txt", mark.prefix(2))] {
            try data.write(to: folder.appending(path: name))
            XCTAssertEqual(try WorkspaceFileService.read(.init(relativePath: name), in: folder).encoding, .utf8, name)
        }
        try mark.write(to: folder.appending(path: "mark.txt"))
        let empty = try WorkspaceFileService.read(.init(relativePath: "mark.txt"), in: folder)
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.encoding.data(empty.text), mark)
        try (mark + Data([0x61, 0, 0x62])).write(to: folder.appending(path: "binary.dat"))
        XCTAssertThrowsError(try WorkspaceFileService.read(.init(relativePath: "binary.dat"), in: folder))
        try (mark + Data([0xB0, 0xA1])).write(to: folder.appending(path: "lossy.txt"))
        let lossy = try WorkspaceFileService.read(.init(relativePath: "lossy.txt"), in: folder)
        XCTAssertTrue(lossy.isLossy)
        XCTAssertFalse(lossy.text.unicodeScalars.contains("\u{FEFF}"))
    }

    private struct EarlierDraft: Codable, Equatable {
        enum Encoding: String, Codable { case utf8, utf16LittleEndian, utf16BigEndian }
        var text: String
        var originalText: String
        var digest: String
        var encoding: Encoding
    }

    func testAnEarlierVersionReadsADraftAndKeepsTheMark() throws {
        let draft = WorkspaceFileDraft(text: "mine", originalText: "theirs", digest: "1", encoding: .utf8WithMark)
        let written = try JSONEncoder().encode(draft)
        let earlier = try JSONDecoder().decode(EarlierDraft.self, from: written)
        XCTAssertEqual(earlier.encoding, .utf8)
        XCTAssertEqual(Array(earlier.text.utf8), Array(mark) + Array("mine".utf8))
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceFileDraft.self, from: written), draft)
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceFileDraft.self, from: JSONEncoder().encode(earlier)), draft)
        for encoding in [WorkspaceFileEncoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
            let plain = WorkspaceFileDraft(text: "가", originalText: "", digest: "2", encoding: encoding)
            XCTAssertEqual(try JSONDecoder().decode(WorkspaceFileDraft.self, from: JSONEncoder().encode(plain)), plain)
        }
    }
}
