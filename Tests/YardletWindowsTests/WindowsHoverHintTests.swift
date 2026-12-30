import XCTest
@testable import NativeHarnessClient

final class WindowsHoverHintTests: XCTestCase {
    func testAHintIsSpokenWhereNothingElseSaysIt() {
        XCTAssertEqual(HoverHint.spoken("C:\\work\\a\\notes.md", beyond: ["notes.md", ""]), "C:\\work\\a\\notes.md")
        XCTAssertEqual(HoverHint.spoken("Play", beyond: ["Playlist.mp3"]), "Play")
        XCTAssertEqual(HoverHint.spoken("notes.md", beyond: ["notes.md"]), "")
        XCTAssertEqual(HoverHint.spoken("", beyond: [""]), "")
    }

    func testOnlyTheNewLinesOfAHintAreSpoken() {
        XCTAssertEqual(HoverHint.spoken("Report\n\n  https://a.test \r\nWaits", beyond: ["Report", "Selected, Waits"]), "https://a.test")
        XCTAssertEqual(HoverHint.spoken("Failed: no answer", beyond: ["Queue, Failed: no answer: Hello"]), "")
        XCTAssertEqual(HoverHint.spoken("One\nTwo", beyond: []), "One, Two")
    }

    func testOfALongHintOnlyAShortFirstLineIsSpoken() {
        let long = String(repeating: "a", count: HoverHint.longestSpoken + 1)
        XCTAssertEqual(HoverHint.spoken("First\n" + long, beyond: []), "First")
        XCTAssertEqual(HoverHint.spoken(long, beyond: []), "")
        XCTAssertEqual(HoverHint.spoken(String(long.dropLast()), beyond: []), String(long.dropLast()))
    }
}
