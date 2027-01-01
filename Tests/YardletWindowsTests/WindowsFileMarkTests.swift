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

    private func read(_ bytes: [UInt8], as name: String) throws -> WorkspaceFileDocument {
        try Data(bytes).write(to: folder.appending(path: name))
        return try WorkspaceFileService.read(.init(relativePath: name), in: folder)
    }

    func testAnOlderKoreanTableIsReadAndNeverWritten() throws {
        let korean: [UInt8] = [0xC0, 0xCC, 0xB8, 0xA7, 0x2C, 0xB0, 0xAA, 0x0D, 0x0A, 0xB0, 0xA1, 0x2C, 0x31, 0x0D, 0x0A]
        for page: UInt32 in [0, 949, 1252, 65001] {
            XCTAssertEqual(WindowsLetters.olderText(Data(korean), onPCWith: page), "이름,값\r\n가,1\r\n", "\(page)")
        }
        let older = try read([0x81, 0x41, 0x0D, 0x0A], as: "table.csv")
        XCTAssertFalse(older.isEditable)
        XCTAssertTrue(older.isLossy)
    }

    func testTheOlderLettersOfThePCComeFirst() {
        let japanese = Data([0x82, 0xA0, 0x82, 0xA2])
        XCTAssertEqual(WindowsLetters.olderText(japanese, onPCWith: 932), "あい")
        XCTAssertEqual(WindowsLetters.olderText(Data([0x63, 0x61, 0x66, 0xE9, 0x2C]), onPCWith: 1252), "café,")
        let quoted = Data([0x93, 0x49, 0x74, 0x92, 0x73, 0x94, 0x20, 0x96, 0x20, 0x64, 0x6F, 0x6E, 0x92, 0x74])
        XCTAssertEqual(WindowsLetters.olderText(quoted, onPCWith: 1252), "“It’s” – don’t")
        XCTAssertNil(WindowsLetters.olderText(Data([0x63, 0x61, 0x66, 0xE9, 0x2C]), onPCWith: 949))
        XCTAssertNil(WindowsLetters.olderText(Data([0x61, 0x81, 0x20]), onPCWith: 1252))
    }

    func testAnErrorInThePCsLettersIsRead() {
        let command: [UInt8] = [0x27, 0x6E, 0x70, 0x78, 0x27, 0xC0, 0xBA, 0x28, 0xB4, 0xC2, 0x29, 0x0D, 0x0A]
        let tail = Data("오류: 가나\n".utf8) + Data(command) + Data("end".utf8)
        XCTAssertEqual(Array(WindowsLetters.printedText(tail, onPCWith: 949).utf8), Array("오류: 가나\n'npx'은(는)\r\nend".utf8))
        XCTAssertEqual(WindowsLetters.printedText(Data([0x66, 0x81, 0x72]), onPCWith: 850), "für")
        XCTAssertEqual(WindowsLetters.printedText(Data("가\r\n\n".utf8), onPCWith: 949), "가\r\n\n")
        XCTAssertEqual(WindowsLetters.printedText(Data([0x61, 0xFF, 0xFF]), onPCWith: 949), "a\u{FFFD}\u{FFFD}")
        XCTAssertEqual(WindowsLetters.printedText(Data(), onPCWith: 949), "")
    }

    func testAnErrorInTwoBytesForEachLetterIsRead() {
        func wide(_ text: String) -> Data { Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) }
        for text in ["There is no distribution of that name.\r\n", "이름의 배포가 없습니다.\r\n코드: 12\r\n"] {
            XCTAssertEqual(WindowsLetters.printedText(Data([0xFF, 0xFE]) + wide(text), onPCWith: 949), text)
            XCTAssertEqual(WindowsLetters.printedText(wide(text), onPCWith: 949), text)
        }
        XCTAssertEqual(WindowsLetters.printedText(Data([0xFF, 0xFE]) + wide("한글"), onPCWith: 949), "한글")
        for text in ["one\0two\0", "one\0two", "가\0나\n"] {
            XCTAssertEqual(WindowsLetters.printedText(Data(text.utf8), onPCWith: 949), text)
        }
    }

    func testWhyATitleOrAModelListFailedIsReadInTheLettersOfThePC() async throws {
        let printed = Data([0xB0, 0xA1, 0xB3, 0xAA]), words = WindowsLetters.printedText(printed)
        XCTAssertThrowsError(try ClaudeTitleRequest.answer(fromOutput: Data(), exitCode: 1, errorOutput: printed)) {
            XCTAssertEqual($0 as? HarnessAdapterError, .processExited(code: 1, message: words))
        }
        let folder = FileManager.default.temporaryDirectory, file = folder.appending(path: "yardlet-printed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try printed.write(to: file)
        let failed = await StructuredHeadlessAdapter.runCatalogCommand(
            URL(filePath: #"C:\Windows\System32\cmd.exe"#), ["/d", "/c", "type \(file.lastPathComponent) 1>&2& exit 1"], workspaceURL: folder)
        XCTAssertThrowsError(try failed.get()) {
            XCTAssertEqual($0 as? HarnessAdapterError, .processExited(code: 1, message: words))
        }
    }

    func testLettersOfNoKindSaySo() throws {
        let broken = try read([0x61, 0xFF, 0xFF, 0x2C, 0x81, 0x20, 0x0A], as: "broken.csv")
        XCTAssertTrue(broken.hasGaps)
        XCTAssertFalse(broken.isEditable)
        let whole = try read(Array("값 \u{FFFD}".utf8), as: "whole.txt")
        XCTAssertFalse(whole.hasGaps)
        XCTAssertTrue(whole.isEditable)
        let wide = try read([0xFF, 0xFE, 0x00, 0xAC], as: "wide.txt")
        XCTAssertEqual(wide.text, "가")
        XCTAssertEqual(wide.encoding, .utf16LittleEndian)
        XCTAssertTrue(wide.isEditable)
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
