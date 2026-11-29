import Foundation
import XCTest
import YardletRemote

/// The phone apps' wire fixtures (mobile-contract/fixtures/wire) against the Mac's own protocol types: each message
/// decodes, encodes back as the Mac writes it, and keeps every field it had. A field the Mac renames or drops then fails
/// here rather than leaving both phone apps checked against a wire the Mac no longer speaks.
final class MobileContractFixtureTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "mobile-contract/fixtures/wire")

    func testWireFixturesRoundTripThroughTheMacsTypes() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.directory.path).filter { $0.hasSuffix(".json") }
        XCTAssertGreaterThanOrEqual(files.count, 5)
        for file in files.sorted() {
            let contents = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.directory.appending(path: file)))
            let fixture = try XCTUnwrap(contents as? [String: Any], file)
            XCTAssertFalse((fixture["description"] as? String ?? "").isEmpty, "\(file) has no description")
            for message in try XCTUnwrap(fixture["messages"] as? [[String: Any]], file) {
                let name = "\(file) \(message["name"] as? String ?? "?")"
                let original = try XCTUnwrap(message["json"] as? [String: Any], name)
                let data = try JSONSerialization.data(withJSONObject: original)
                let encoded: Data
                switch message["type"] as? String {
                case "RemoteResponse":
                    let value = try JSONDecoder().decode(RemoteResponse.self, from: data)
                    XCTAssertFalse(value.re.isEmpty, name)
                    encoded = try RemoteJSON.encoder.encode(value)
                    XCTAssertEqual(try JSONDecoder().decode(RemoteResponse.self, from: encoded), value, name)
                case "RemoteEvent":
                    let value = try JSONDecoder().decode(RemoteEvent.self, from: data)
                    encoded = try RemoteJSON.encoder.encode(value)
                    XCTAssertEqual(try JSONDecoder().decode(RemoteEvent.self, from: encoded), value, name)
                case "RemoteRequestEnvelope":
                    let value = try RemoteRequestEnvelope.decode(data).get()
                    XCTAssertEqual(value.id, original["id"] as? String, name)
                    XCTAssertEqual(value.request.type, original["type"] as? String, name)
                    encoded = value.encoded()
                    XCTAssertEqual(try RemoteRequestEnvelope.decode(encoded).get(), value, name)
                default:
                    XCTFail("\(name): unknown type")
                    continue
                }
                let again = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any], name)
                for path in Self.missing(original, from: again, at: "") {
                    XCTFail("\(name): the Mac no longer writes \(path) as the fixture has it")
                }
            }
        }
    }

    /// The paths in `fixture` that `encoded` lacks or holds another value at.
    private static func missing(_ fixture: Any, from encoded: Any?, at path: String) -> [String] {
        switch fixture {
        case let object as [String: Any]:
            guard let other = encoded as? [String: Any] else { return [path.isEmpty ? "the message" : path] }
            return object.keys.sorted().flatMap { missing(object[$0]!, from: other[$0], at: path.isEmpty ? $0 : "\(path).\($0)") }
        case let array as [Any]:
            guard let other = encoded as? [Any], other.count == array.count else { return [path] }
            return array.indices.flatMap { missing(array[$0], from: other[$0], at: "\(path)[\($0)]") }
        default:
            guard let other = encoded, (fixture as? NSObject)?.isEqual(other) == true else { return [path] }
            return []
        }
    }
}
