import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsConnectorSignInTests: XCTestCase {
    func testTheCredentialStoreKeepsOneSealedFilePerConnector() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-connector-credentials-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowsConnectorCredentialStore(directory: directory)
        let id = Foundation.UUID()
        XCTAssertNil(try store.load(id))

        let first = ConnectorCredential(kind: .oauth, accessToken: "secret-access", refreshToken: "secret-refresh",
                                        expiresAt: Date(timeIntervalSince1970: 1_800_000_000), clientID: "c1")
        try store.save(first, for: id)
        XCTAssertEqual(try store.load(id), first)
        let sealed = try Data(contentsOf: directory.appending(path: id.uuidString))
        XCTAssertNil(sealed.range(of: Data("secret-access".utf8)), "The file holds no token in the clear")
        XCTAssertNil(sealed.range(of: Data("secret-refresh".utf8)))

        let long = ConnectorCredential(kind: .token, accessToken: String(repeating: "t", count: 8_000))
        try store.save(long, for: id)
        XCTAssertEqual(try store.load(id), long, "Saving again replaces the file, past Credential Manager's size limit")

        let other = Foundation.UUID()
        try store.save(.token("other"), for: other)
        try store.delete(id)
        XCTAssertNil(try store.load(id))
        XCTAssertEqual(try store.load(other), .token("other"))
        XCTAssertNoThrow(try store.delete(id), "Deleting a missing credential is not an error")
    }

    func testACredentialSealedForAnotherPurposeIsRefused() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-connector-credentials-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = Foundation.UUID()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"kind\":\"token\",\"accessToken\":\"planted\"}".utf8)
            .write(to: directory.appending(path: id.uuidString))
        XCTAssertThrowsError(try WindowsConnectorCredentialStore(directory: directory).load(id))
    }

    func testTheLoopbackListenerTakesTheRedirectAndRefusesOtherPaths() async throws {
        let loopback = try WindowsOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        XCTAssertEqual(loopback.redirectURI.host(), "127.0.0.1")
        XCTAssertEqual(loopback.redirectURI.path(), "/callback")
        let session = URLSession(configuration: .ephemeral)
        var other = URLComponents(url: loopback.redirectURI, resolvingAgainstBaseURL: false)!
        other.path = "/favicon.ico"
        let (_, otherResponse) = try await session.data(from: other.url!)
        XCTAssertEqual((otherResponse as? HTTPURLResponse)?.statusCode, 404)

        for query in ["?error=access_denied", "?code=abc&state=other", ""] {
            let stray = URL(string: loopback.redirectURI.absoluteString + query)!
            let (_, strayResponse) = try await session.data(from: stray)
            XCTAssertEqual((strayResponse as? HTTPURLResponse)?.statusCode, 404, query)
        }

        async let callback = loopback.callback()
        let redirect = URL(string: loopback.redirectURI.absoluteString + "?code=abc&state=xyz")!
        let (page, response) = try await session.data(from: redirect)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("Yardlet"))
        let received = try await callback
        XCTAssertEqual(try ConnectorOAuth.code(fromCallback: received, expectedState: "xyz"), "abc")
    }

    func testAFixedPortIsTakenOnlyOnce() throws {
        let first = try WindowsOAuthLoopback.start(state: "a")
        defer { first.stop() }
        let port = try XCTUnwrap(first.redirectURI.port)
        XCTAssertThrowsError(try WindowsOAuthLoopback.start(port: UInt16(port), state: "b")) {
            XCTAssertEqual($0.localizedDescription, L10n.string(
                "Another sign-in is still waiting for the browser. Finish or cancel it, then try again."))
        }
        first.stop()
        let again = try WindowsOAuthLoopback.start(port: UInt16(port), state: "c")
        again.stop()
    }

    func testAPortAnotherAppHoldsIsNotCalledASignIn() throws {
        XCTAssertTrue(WindowsSockets.isStarted)
        let other = socket(AF_INET, SOCK_STREAM, 0)
        defer { closesocket(other) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        XCTAssertEqual(inet_pton(AF_INET, "127.0.0.1", &address.sin_addr), 1)
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(other, $0, length) == 0 && getsockname(other, $0, &length) == 0 }
        }
        XCTAssertTrue(isBound)
        let port = UInt16(bigEndian: address.sin_port)
        XCTAssertThrowsError(try WindowsOAuthLoopback.start(port: port, state: "a")) {
            XCTAssertEqual($0.localizedDescription, L10n.format(
                "Port %@ is in use by another app, and this sign-in needs it. Close that app or restart the PC, then try again.",
                String(port)))
        }
    }

    func testWaitingForTheRedirectEndsWhenCancelledOrStopped() async throws {
        let loopback = try WindowsOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        let waiting = Task { try await loopback.callback() }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("The wait should end with a cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        let stopped = try WindowsOAuthLoopback.start(state: "xyz")
        let pending = Task { try await stopped.callback() }
        try await Task.sleep(for: .milliseconds(20))
        stopped.stop()
        do {
            _ = try await pending.value
            XCTFail("Stopping should end the wait")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
