import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsSilentSignInTests: XCTestCase {
    func testStoppingDoesNotWaitForAConnectionThatSaysNothing() throws {
        let loopback = try WindowsOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        let port = try XCTUnwrap(loopback.redirectURI.port)
        let client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue)
        XCTAssertNotEqual(client, INVALID_SOCKET)
        defer { closesocket(client) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        _ = inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let connected = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(connected, 0)
        Thread.sleep(forTimeInterval: 0.3)
        let start = Date()
        loopback.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.8)
    }
}
