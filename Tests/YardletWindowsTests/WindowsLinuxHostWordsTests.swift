import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsLinuxHostWordsTests: XCTestCase {
    private func computer() -> RemoteHostModel {
        RemoteHostModel(host: RemoteSavedHost(name: "srv", hostKey: Data(repeating: 7, count: 32), direct: []), clientKey: .generate(),
                        hello: RemoteHandshakeHello(name: "Client"), store: nil, cache: nil)
    }

    private func settle(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }

    private func connected(waits: [Duration] = []) async throws -> RemoteHostModel {
        let model = computer()
        model.newTaskWaits = waits
        model.deliver = { [weak model] id, _ in
            await MainActor.run { model?.handle(.response(RemoteResponse(re: id))) }
            return true
        }
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        try await settle { model.hasSnapshot }
        return model
    }

    func testOnlyAComputerThatWasAskedLongEnoughHasNoAgent() async throws {
        let none = L10n.format("No coding agent was found on %@. Install one there. If it was just installed, start Yardlet there again.", "srv")
        let starting = try await connected(waits: [.seconds(3_600)])
        XCTAssertEqual(starting.noAgentLine, L10n.format("Connecting to %@…", "srv"))
        starting.stop()
        let model = try await connected(waits: [.milliseconds(5)])
        try await settle { model.noAgentLine == none }
        XCTAssertNil(model.newTask)
    }

    func testAnAddressOfAComputerWithoutABrowserDoesNotAskForAnUpdate() async throws {
        let unknown = computer(), address = try XCTUnwrap(URL(string: "http://localhost:3000/"))
        XCTAssertTrue(unknown.openHostBrowserLink(address, taskID: "a"))
        XCTAssertEqual(unknown.commandError, unknown.awayLine)
        let model = try await connected()
        XCTAssertFalse(model.openHostBrowserLink(try XCTUnwrap(URL(string: "https://example.test/")), taskID: "a"))
        XCTAssertNil(model.commandError)
        XCTAssertTrue(model.openHostBrowserLink(address, taskID: "a"))
        XCTAssertEqual(model.commandError, L10n.format("This address opens only on %@, and Yardlet there has no browser.", "srv"))
    }

    func testAConnectionLinkCutIntoLinesIsPutTogether() throws {
        let link = "yardlet-remote://pair?v=1&k=abc&h=10.0.0.4"
        for cut in ["yardlet-remote://pair?v=1\r\n&k=abc\r\n&h=10.0.0.4\r\n", "  yardlet-remote://pair?v=1&k=a \n  bc&h=10.0.0.4", link] {
            XCTAssertEqual(RemoteHostDirectory.joined(link: cut), link)
        }
    }

    func testAPublicAddressIsNotCalledTheSameNetwork() {
        func words(_ address: String) -> String { RemoteConnectionText.line(.connected(.direct(address))) }
        for address in ["192.168.0.4:47831", "10.1.2.3", "[fd00::4]:47831", "srv.local:47831"] {
            XCTAssertEqual(words(address), L10n.string("Connected on the same network"), address)
        }
        XCTAssertEqual(words("100.80.1.2:47831"), L10n.string("Connected over Tailscale"))
        for address in ["203.0.113.9:47831", "[2001:db8::9]:47831"] {
            XCTAssertEqual(words(address), L10n.string("Connected directly"), address)
        }
    }
}
