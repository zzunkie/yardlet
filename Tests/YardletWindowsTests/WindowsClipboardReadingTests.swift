import Foundation
import WinSDK
import XCTest

@testable import NativeHarnessClient

final class WindowsClipboardReadingTests: XCTestCase {
    func testAClipboardInUseIsAskedAgainForAShortWhile() {
        func ask(freeAt free: Int) -> (opened: Bool, asked: Int, pauses: Int) {
            var asked = 0, pauses = 0
            let opened = WindowsClipboard.succeeds(pause: { pauses += 1 }) {
                asked += 1
                return asked == free
            }
            return (opened, asked, pauses)
        }
        XCTAssertTrue(ask(freeAt: 1) == (true, 1, 0))
        XCTAssertTrue(ask(freeAt: 3) == (true, 3, 2))
        XCTAssertTrue(ask(freeAt: 9) == (false, 4, 3))
    }

    private func descriptors(_ names: [String], count: Int? = nil) -> Data {
        let size = MemoryLayout<FILEDESCRIPTORW>.size
        var data = withUnsafeBytes(of: UInt32(count ?? names.count).littleEndian) { Data($0) }
        for name in names {
            var entry = Data(count: size - 520)
            for unit in name.utf16 { entry.append(contentsOf: [UInt8(unit & 0xFF), UInt8(unit >> 8)]) }
            data.append(entry + Data(count: size - entry.count))
        }
        return data
    }

    func testFilesWithoutAPlaceOnDiskAreNamed() {
        XCTAssertEqual(MemoryLayout<FILEDESCRIPTORW>.size, 592)
        XCTAssertEqual(WindowsClipboard.names(inDescriptors: descriptors(["보고서 1.pdf", "묶음\\사진.png"])), ["보고서 1.pdf", "사진.png"])
        XCTAssertEqual(WindowsClipboard.names(inDescriptors: descriptors(["a.txt"], count: 9_000)), ["a.txt"])
        XCTAssertEqual(WindowsClipboard.names(inDescriptors: descriptors([String(repeating: "가", count: 260)])).first?.count, 260)
        XCTAssertEqual(WindowsClipboard.names(inDescriptors: Data([1, 0])), [])
        XCTAssertEqual(WindowsClipboard.names(inDescriptors: Data()), [])
    }

    func testTheNoticeNamesAFewFilesAndNeverNone() {
        let words = "Can't be attached from where it is: %@. Save it to a folder first, then attach it from there."
        XCTAssertEqual(WindowsClipboard.unsavedNotice(["a", "b", "c"]), L10n.format(words, "a, b, c"))
        XCTAssertEqual(WindowsClipboard.unsavedNotice(["a", "b", "c", "d"]), L10n.format(words, "a, b, c…"))
        XCTAssertFalse(WindowsClipboard.unsavedNotice([]).contains("%@"))
    }
}
