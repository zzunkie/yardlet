import Foundation
import XCTest

/// The phone apps' contract in the source tree (mobile-contract/README.md), and the iPhone app's sources it is checked
/// against. scripts/check-mobile-parity.py reads the same sources the same way, for CI runs that build no Swift.
enum MobileContract {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let directory = root.appending(path: "mobile-contract")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: directory.appending(path: path))
    }

    static func json(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(path)) as? [String: Any], path)
    }

    static func files(in folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: folder).path)
            .filter { $0.hasSuffix(".json") }.sorted().map { "\(folder)/\($0)" }
    }

    static func source(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    /// One of a fixture file's cases, as the type a platform decodes it into.
    static func decode<Value: Decodable>(_ type: Value.Type, _ value: Any?) throws -> Value {
        let value = try XCTUnwrap(value)
        return try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
    }

    // MARK: - The iPhone app's sources

    /// `YardletPalette`'s colors in YardletTheme.swift, by name (`status.<name>` inside `Status`) as `#RRGGBB` light and
    /// dark, and the names that stand for another (`dangerText = error`).
    static func iOSPalette() throws -> (colors: [String: [String]], aliases: [String: String]) {
        let text = try source("Apps/iOS/Yardlet/Views/YardletTheme.swift")
        var colors: [String: [String]] = [:]
        var aliases: [String: String] = [:]
        var inStatus = false
        let hex = #"0x([0-9A-Fa-f]{6})"#
        let adaptive = try NSRegularExpression(pattern: #"static let (\w+) = adaptive\(light: "# + hex + ", dark: " + hex + #"\)"#)
        let uiColor = try NSRegularExpression(pattern: #"static var (\w+)UIColor: UIColor \{ uiColor\(light: "# + hex + ", dark: " + hex + #"\) \}"#)
        let alias = try NSRegularExpression(pattern: #"static let (\w+) = (\w+)$"#)
        func groups(_ regex: NSRegularExpression, _ line: String) -> [String]? {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range) else { return nil }
            return (1..<match.numberOfRanges).map { String(line[Range(match.range(at: $0), in: line)!]) }
        }
        func add(_ name: String, _ light: String, _ dark: String) {
            let value = ["#" + light.uppercased(), "#" + dark.uppercased()]
            if let earlier = colors[name] { XCTAssertEqual(earlier, value, "\(name) is defined twice with different values") }
            colors[name] = value
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("enum Status {") { inStatus = true; continue }
            if inStatus, line == "}" { inStatus = false; continue }
            if let found = groups(adaptive, line) {
                add(inStatus ? "status." + found[0] : found[0], found[1], found[2])
            } else if let found = groups(uiColor, line) {
                add(found[0], found[1], found[2])
            } else if !inStatus, let found = groups(alias, line), found[1] != "Color" {
                aliases[found[0]] = found[1]
            }
        }
        return (colors, aliases)
    }

    /// `WidgetDocument.policy` in WidgetView.swift, one directive and its sources to an entry.
    static func iOSWidgetPolicy() throws -> [[String]] {
        let text = try source("Apps/iOS/Yardlet/Views/WidgetView.swift")
        let start = try XCTUnwrap(text.range(of: "static let policy = ["), "WidgetDocument.policy")
        let end = try XCTUnwrap(text.range(of: "].joined(separator: \"; \")", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        let regex = try NSRegularExpression(pattern: #""([^"]*)""#)
        let string = String(body)
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map {
            String(string[Range($0.range(at: 1), in: string)!]).split(separator: " ").map(String.init)
        }
    }
}
