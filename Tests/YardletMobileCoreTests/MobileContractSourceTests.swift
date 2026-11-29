import Foundation
import XCTest

/// The iPhone app's palette, metrics, Korean line breaks and widget policy are the contract's (mobile-contract/tokens.json
/// and widget-policy.json): a value changed on one side only fails here, so the Android app can follow the contract.
final class MobileContractSourceTests: XCTestCase {
    func testThePaletteIsTheContracts() throws {
        let tokens = try MobileContract.json("tokens.json")
        var expected: [String: [String]] = [:]
        for (group, prefix) in [("palette", ""), ("status", "status.")] {
            let entries = try XCTUnwrap(tokens[group] as? [String: [String: Any]], group)
            for (name, entry) in entries {
                expected[prefix + name] = [try XCTUnwrap(entry["light"] as? String), try XCTUnwrap(entry["dark"] as? String)]
            }
        }
        let ios = try MobileContract.iOSPalette()
        XCTAssertEqual(ios.colors, expected)
        XCTAssertEqual(ios.aliases, try XCTUnwrap(tokens["aliases"] as? [String: String]))
    }

    func testMetricsAndKoreanLineBreaksAreTheContracts() throws {
        let tokens = try MobileContract.json("tokens.json")
        let theme = try MobileContract.source("Apps/iOS/Yardlet/Views/YardletTheme.swift")
        let metrics = try XCTUnwrap(tokens["metrics"] as? [String: Int])
        let regex = try NSRegularExpression(pattern: #"static let (\w+): CGFloat = (\d+)"#)
        var found: [String: Int] = [:]
        for match in regex.matches(in: theme, range: NSRange(theme.startIndex..., in: theme)) {
            found[String(theme[Range(match.range(at: 1), in: theme)!])] = Int(theme[Range(match.range(at: 2), in: theme)!])
        }
        XCTAssertEqual(found, metrics)

        let typography = try XCTUnwrap((tokens["typography"] as? [String: Any])?["ios"] as? [String: Any])
        let strategy = try XCTUnwrap(typography["lineBreakStrategy"] as? String)
        let mode = try XCTUnwrap(typography["lineBreakMode"] as? String)
        let spacing = try XCTUnwrap(typography["proseLineSpacing"] as? Int)
        XCTAssertTrue(theme.contains("style.lineBreakStrategy = .\(strategy)"))
        XCTAssertTrue(theme.contains("style.lineBreakMode = .\(mode)"))
        XCTAssertTrue(theme.contains("paragraphStyle(lineSpacing: CGFloat = \(spacing))"))
    }

    func testTheWidgetPolicyIsTheContracts() throws {
        let policy = try MobileContract.json("widget-policy.json")
        let directives = try XCTUnwrap(policy["contentSecurityPolicy"] as? [[String]])
        XCTAssertEqual(try MobileContract.iOSWidgetPolicy(), directives)

        // The hosts a widget may load from are exactly the https sources of its script, style and font directives.
        let hosts = try XCTUnwrap(policy["allowedHosts"] as? [String: [String]])
        for (kind, directive) in [("scripts", "script-src"), ("styles", "style-src"), ("fonts", "font-src")] {
            let sources = try XCTUnwrap(directives.first { $0.first == directive }).dropFirst()
            XCTAssertEqual(sources.filter { $0.hasPrefix("https://") }.map { String($0.dropFirst(8)) }, hosts[kind], kind)
        }

        let widget = try MobileContract.source("Apps/iOS/Yardlet/Views/WidgetView.swift")
        let document = try XCTUnwrap(policy["document"] as? [String: Any])
        let headers = try XCTUnwrap(document["responseHeaders"] as? [String: String])
        for (name, value) in headers {
            XCTAssertTrue(widget.contains("\"\(name)\": \"\(value)\""), name)
        }
        XCTAssertTrue(widget.contains("\"Content-Security-Policy\": WidgetDocument.policy"))
        let referrer = try XCTUnwrap(document["metaReferrer"] as? String)
        XCTAssertTrue(widget.contains("<meta name=\"referrer\" content=\"\(referrer)\">"))
        XCTAssertTrue(widget.contains("<meta http-equiv=\"Content-Security-Policy\" content=\"\\(policy)\">"))

        let storage = try XCTUnwrap(policy["storage"] as? [String: Any])
        XCTAssertEqual(storage["persistent"] as? Bool, false)
        XCTAssertTrue(widget.contains("configuration.websiteDataStore = .nonPersistent()"))

        let heights = try XCTUnwrap(policy["inlineHeight"] as? [String: Int])
        for (name, key) in [("minInlineHeight", "min"), ("maxInlineHeight", "max"), ("initialInlineHeight", "initial")] {
            XCTAssertTrue(widget.contains("static let \(name): CGFloat = \(try XCTUnwrap(heights[key]))"), name)
        }
    }
}
