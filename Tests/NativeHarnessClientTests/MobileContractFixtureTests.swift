import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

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

    func testTheMacReadsAHandoffRecordAsThePhonesAreToldTo() throws {
        let url = Self.directory.deletingLastPathComponent().appending(path: "projection/handoff-record.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let headings = ["firstRequest": "First request", "yourMessages": "Your messages",
                        "recentConversation": "Recent conversation", "changedFiles": "Changed files", "noteToAI": "Note to the AI"]
        let speakers = ["you": "You", "ai": "AI", "plan": "Plan", "anotherTask": "Another task", "scheduledTask": "Scheduled task"]
        func expected(_ entry: [String: Any]) throws -> [String?] {
            let speaker = (entry["speaker"] as? String).map { $0 == "from" ? L10n.format("From %@", entry["from"] as? String ?? "")
                : L10n.string(speakers[$0] ?? $0) }
            let count = entry["count"] as? Int ?? 0
            let text: String? = switch entry["note"] as? String {
            case nil: entry["text"] as? String
            case "nothing": L10n.string("None")
            case "firstRequestLeftOut": L10n.string("The first request was left out.")
            case "replyBeginningLeftOut": L10n.string("The beginning of this reply was left out.")
            case "olderMessagesLeftOut": HarnessHandoffState.omittedMessages(count)
            case "olderRepliesLeftOut": HarnessHandoffState.omittedReplies(count)
            case "olderFilesLeftOut":
                L10n.counted(count, "%lld older changed file was left out.", "%lld older changed files were left out.")
            case let other?: other
            }
            return [entry["style"] as? String, speaker, text]
        }
        func shown(_ entry: HandoffRecord.Entry) -> [String?] {
            let style = switch entry.style {
            case .words: "words"
            case .reply: "reply"
            case .quote: "quote"
            case .note: "note"
            }
            return [style, entry.speaker, entry.text]
        }
        for test in try XCTUnwrap(fixture["cases"] as? [[String: Any]]) {
            let name = test["name"] as? String ?? "?"
            let record = HandoffRecord(try XCTUnwrap(test["text"] as? String, name))
            let sections = try XCTUnwrap(test["expect"] as? [[String: Any]], name)
            XCTAssertEqual(record.sections.map(\.title), sections.map { ($0["heading"] as? String).map { L10n.string(headings[$0] ?? $0) } },
                           name)
            for (section, want) in zip(record.sections, sections) {
                let entries = try XCTUnwrap(want["entries"] as? [[String: Any]], name)
                XCTAssertEqual(section.entries.map(shown), try entries.map(expected), name)
            }
        }
    }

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
