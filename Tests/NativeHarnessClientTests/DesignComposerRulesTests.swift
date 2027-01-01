import Foundation
import XCTest
@testable import NativeHarnessClient

final class DesignComposerRulesTests: XCTestCase {
    func testOnlyAPictureASoundOrAPDFSentAsAFileIsMarkedAsAPath() {
        func mention(_ name: String) -> CodexUserInput {
            .mention(name: name, path: URL(fileURLWithPath: "/shop/" + name))
        }
        for name in ["plan.PDF", "photo.png", "voice.m4a"] { XCTAssertTrue(mention(name).goesAsPath, name) }
        for name in ["main.swift", "notes"] { XCTAssertFalse(mention(name).goesAsPath, name) }
        XCTAssertFalse(CodexUserInput.localImage(URL(fileURLWithPath: "/shop/photo.png"), detail: .auto).goesAsPath)
    }
}
