import Foundation
import Observation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostRefusalTests: XCTestCase {
    private func makeModel() -> RemoteHostModel {
        RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                        clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
    }

    func testARefusalNamesTheComputerOnce() {
        let refusals = HostRefusals()
        refusals.tell(RemoteHostModel.notConnected, host: "Studio") { false }
        XCTAssertEqual(refusals.notice, L10n.format("Can't reach %@ right now.", "Studio"))
        refusals.tell(RemoteError(.rateLimited), host: "Studio") { false }
        XCTAssertEqual(refusals.notice,
                       L10n.format("%@: %@", "Studio", L10n.string("Too many requests. Try again in a moment.")))
        refusals.clear()
        XCTAssertNil(refusals.notice)
    }

    @MainActor @Observable
    final class Link {
        var isConnected = false
    }

    private func settle() async {
        for _ in 0..<1_000 { await Task.yield() }
    }

    func testALostConnectionIsToldUntilTheComputerIsBack() async {
        let refusals = HostRefusals(), link = Link()
        link.isConnected = true
        refusals.tell(RemoteHostModel.notConnected, host: "Studio") { link.isConnected }
        await settle()
        XCTAssertNotNil(refusals.notice, "a drop that isn't noted yet is told too")
        link.isConnected = false
        await settle()
        XCTAssertNotNil(refusals.notice)
        link.isConnected = true
        await settle()
        XCTAssertNil(refusals.notice)
    }

    func testOtherRefusalsStayWhenAComputerIsBack() async {
        let refusals = HostRefusals(), link = Link()
        refusals.tell(RemoteHostModel.notConnected, host: "Studio") { link.isConnected }
        refusals.tell(RemoteError(.rateLimited), host: "Studio") { link.isConnected }
        let words = refusals.notice
        link.isConnected = true
        await settle()
        XCTAssertNotNil(words)
        XCTAssertEqual(refusals.notice, words)
    }

    func testTasksOfAComputerThatIsAwayAreNotChanged() {
        let source = TaskSource.remote(makeModel())
        XCTAssertFalse(source.reachesTasks)
        XCTAssertFalse(source.changesTasks)
    }
}
