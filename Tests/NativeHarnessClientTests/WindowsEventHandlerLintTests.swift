import Foundation
import XCTest

final class WindowsEventHandlerLintTests: XCTestCase {
    private static let handlerOnPassingObject = try! NSRegularExpression(
        pattern: #"(?:\)|\.(?:appWindow|child|content|contextFlyout|coreWebView2|flyout|mediaPlayer|parent|xamlRoot))[?!]?\.\w+\.addHandler\b"#
    )

    private static func hangsOnPassingObject(_ text: String) -> Bool {
        handlerOnPassingObject.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func testHandlersAreHungOnObjectsThatStay() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertTrue(files.contains { $0.lastPathComponent == "RemoteHostWindow.swift" })
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                Self.hangsOnPassingObject(text),
                "\(file.path) adds an event handler to an object that nothing holds. A property of a WinUI object gives a new "
                    + "Swift object each time, and its event is gone with it before the handler is added, without an error. "
                    + "Bind the object with let or if let first."
            )
        }
    }

    func testTheRuleRecognizesPassingObjects() {
        XCTAssertTrue(Self.hangsOnPassingObject("window.appWindow.closing.addHandler { _, _ in }"))
        XCTAssertTrue(Self.hangsOnPassingObject("element.mediaPlayer?.mediaFailed.addHandler { _, _ in }"))
        XCTAssertTrue(Self.hangsOnPassingObject("(scroller.content as? FrameworkElement)?.sizeChanged.addHandler { _, _ in }"))
        XCTAssertFalse(Self.hangsOnPassingObject("appWindow.closing.addHandler { _, _ in }"))
        XCTAssertFalse(Self.hangsOnPassingObject("card.field.loaded.addHandler { _, _ in }"))
        XCTAssertFalse(Self.hangsOnPassingObject("content.sizeChanged.addHandler { _, _ in }"))
    }
}
