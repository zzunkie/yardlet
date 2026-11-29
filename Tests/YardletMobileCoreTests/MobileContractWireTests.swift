import Foundation
import XCTest
import YardletRemote

/// The wire fixtures (mobile-contract/fixtures/wire) read as a phone reads them: a response or an event as
/// RemoteHostConnection decodes it, a request as the Mac reads it. requests.json holds one of every request the manifest
/// lists, so a request a phone starts sending comes with a fixture.
final class MobileContractWireTests: XCTestCase {
    func testThePhoneReadsEveryWireFixture() throws {
        let files = try MobileContract.files(in: "fixtures/wire")
        XCTAssertGreaterThanOrEqual(files.count, 5)
        for file in files {
            let messages = try XCTUnwrap(MobileContract.json(file)["messages"] as? [[String: Any]], file)
            XCTAssertFalse(messages.isEmpty, file)
            for message in messages {
                let name = "\(file) \(message["name"] as? String ?? "?")"
                let json = try JSONSerialization.data(withJSONObject: try XCTUnwrap(message["json"], name))
                switch message["type"] as? String {
                case "RemoteResponse":
                    let response = try JSONDecoder().decode(RemoteResponse.self, from: json)
                    XCTAssertTrue(response.ok, name)
                case "RemoteEvent":
                    _ = try JSONDecoder().decode(RemoteEvent.self, from: json)
                case "RemoteRequestEnvelope":
                    if case let .failure(failure) = RemoteRequestEnvelope.decode(json) {
                        XCTFail("\(name): \(failure.error)")
                    }
                default:
                    XCTFail("\(name): unknown type \(message["type"] ?? "nil")")
                }
            }
        }
    }

    func testRequestsHoldOneOfEachRequestTheManifestLists() throws {
        let features = try XCTUnwrap(MobileContract.json("manifest.json")["features"] as? [[String: Any]])
        let listed = Set(features.flatMap { $0["requests"] as? [String] ?? [] })
        let messages = try XCTUnwrap(MobileContract.json("fixtures/wire/requests.json")["messages"] as? [[String: Any]])
        var types: [String] = []
        for message in messages {
            let json = try JSONSerialization.data(withJSONObject: try XCTUnwrap(message["json"]))
            let envelope = try RemoteRequestEnvelope.decode(json).get()
            types.append(envelope.request.type)
        }
        XCTAssertEqual(types.count, Set(types).count, "A request appears twice")
        XCTAssertEqual(Set(types), listed)
    }
}
