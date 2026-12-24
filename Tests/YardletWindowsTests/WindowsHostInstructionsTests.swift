import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostInstructionsTests: XCTestCase {
    func testWordsTypedWhileAHostIsAwayAreKept() async {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        model.scheduleHostInstructionsSave("Typed while away")
        let isSaved = await model.saveHostInstructions("Typed while away")
        XCTAssertFalse(isSaved)
        XCTAssertEqual(model.unsavedInstructions, "Typed while away")
        model.closeSettings()
        XCTAssertEqual(model.unsavedInstructions, "Typed while away", "they are sent once the host is back")
    }
}
