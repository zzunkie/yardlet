import Foundation
import XCTest

final class WindowsCallbackLintTests: XCTestCase {
    private static let isolatedCallback = try! NSRegularExpression(
        pattern: #"\bNotify\w*Change\w*\s*\([^{}]*\{\s*(?!@Sendable\b)\S"#
    )

    private static func passesIsolatedCallback(_ text: String) -> Bool {
        isolatedCallback.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func testCallbacksForNetworkChangesBelongToNoActor() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertTrue(files.contains { $0.lastPathComponent == "WindowsNetworkWatch.swift" })
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                Self.passesIsolatedCallback(text),
                "\(file.path) hands Windows a callback for network changes that isn't @Sendable. In a main actor method the "
                    + "closure is on the main actor, and Windows calls it on a thread of its own, which ends the app."
            )
        }
    }

    func testTheRuleRecognizesCallbacks() {
        XCTAssertTrue(Self.passesIsolatedCallback("_ = NotifyRouteChange2(family, { context, _, _ in }, at, 0, &routes)"))
        XCTAssertTrue(Self.passesIsolatedCallback("NotifyIpInterfaceChange(ADDRESS_FAMILY(AF_UNSPEC), {\n    changed($0) }, at, 0, &handle)"))
        XCTAssertFalse(Self.passesIsolatedCallback("NotifyRouteChange2(family, { @Sendable context, _, _ in }, at, 0, &routes)"))
        XCTAssertFalse(Self.passesIsolatedCallback("NotifyUnicastIpAddressChange(family, changed, at, 0, &handle)"))
        XCTAssertFalse(Self.passesIsolatedCallback("_ = CancelMibChangeNotify2(handle)"))
    }
}
