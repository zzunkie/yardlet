import Foundation
import XCTest
@testable import NativeHarnessClient

final class WholeNumberLintTests: XCTestCase {
    private static let trappingConversions = [
        #"doubleValue\??\.(?:flatMap|map)\s*\{\s*U?Int(?:8|16|32|64)?\(\$0"#,
        #"\.number\((?:let )?(\w+)\)\??\s*:\s*(?:return )?U?Int(?:8|16|32|64)?\(\1\b"#,
        #"<=\s*Double\(U?Int(?:64)?\.max\)"#,
        #"\bU?Int(?:8|16|32|64)?\(number\("#,
        #"\bU?Int(?:8|16|32)\(\w+\??\["\w+"\] as\? Int\b"#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static func convertsUnchecked(_ text: String) -> Bool {
        trappingConversions.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    func testANumberFromJSONIsMadeWholeSafely() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 500)
        for file in files {
            XCTAssertFalse(
                Self.convertsUnchecked(try String(contentsOf: file, encoding: .utf8)),
                "\(file.path) makes a number from JSON whole without a check, and one that does not fit ends the app. "
                    + "Use init(exactly:) or init(saturating:)."
            )
        }
    }

    func testTheRuleRecognizesUncheckedConversions() {
        XCTAssertTrue(Self.convertsUnchecked("value?.doubleValue.map { Int64($0) }"))
        XCTAssertTrue(Self.convertsUnchecked("case let .number(number)?: Int(number)"))
        XCTAssertTrue(Self.convertsUnchecked("case .number(let number)?: Int(number)"))
        XCTAssertTrue(Self.convertsUnchecked("number <= Double(UInt64.max)"))
        XCTAssertTrue(Self.convertsUnchecked(#"Int32(number(input["x"]).rounded())"#))
        XCTAssertTrue(Self.convertsUnchecked(#"UInt32(input["modifiers"] as? Int ?? 0)"#))
        XCTAssertFalse(Self.convertsUnchecked(#"Int32(saturating: number(input["x"]).rounded())"#))
        XCTAssertFalse(Self.convertsUnchecked(#"UInt32(clamping: input["modifiers"] as? Int ?? 0)"#))
        XCTAssertFalse(Self.convertsUnchecked("value?.doubleValue.map { Int64(saturating: $0) }"))
        XCTAssertFalse(Self.convertsUnchecked("case let .number(number)?: Int(exactly: number)"))
        XCTAssertFalse(Self.convertsUnchecked("case let .number(number)? where abs(number) < 9.0e15: Int(number)"))
        XCTAssertFalse(Self.convertsUnchecked("number <= Double(Int32.max)"))
    }

    func testANumberThatDoesNotFitTakesTheNearestOne() {
        XCTAssertEqual([Int(saturating: 2.9), Int(saturating: -2.9)], [2, -2])
        XCTAssertEqual([Int(saturating: 1e300), Int(saturating: -1e300), Int(saturating: .nan)], [.max, .min, 0])
        XCTAssertEqual(JSONValue.number(12.7).unsignedCount, 12)
        XCTAssertNil(JSONValue.number(18_446_744_073_709_551_616).unsignedCount)
        XCTAssertNil(CodexReviewComment(attributes: ["title": "a", "body": "b"]))
        XCTAssertEqual(CodexReviewComment(attributes: ["title": "a", "body": "b", "file": "c", "start": "1e300"])?.startLine, 1)
    }
}
