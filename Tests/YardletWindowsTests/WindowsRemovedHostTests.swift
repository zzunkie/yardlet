import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsRemovedHostTests: XCTestCase {
    func testAComputerRemovedWhileItConnectsStaysAway() {
        let store = RemoteHostStore(fileURL: nil)
        let saved = RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: [])
        store.save(saved)
        let model = RemoteHostModel(host: saved, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"),
                                    store: store)
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        XCTAssertEqual(store.all().map(\.id), [saved.id])
        store.remove(saved.id)
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        XCTAssertEqual(store.all().map(\.id), [])
    }

    func testAChoiceMadeElsewhereOutlivesTheNextConnection() {
        let store = RemoteHostStore(fileURL: nil)
        var saved = RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: [])
        store.save(saved)
        let model = RemoteHostModel(host: saved, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"),
                                    store: store)
        saved.autoConnect = false
        store.save(saved)
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        XCTAssertEqual(store.host(saved.id)?.autoConnect, false)
    }
}
