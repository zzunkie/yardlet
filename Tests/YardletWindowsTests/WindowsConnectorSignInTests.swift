import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import XCTest
@testable import NativeHarnessClient

private struct Unreachable: ConnectorHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
}

private final class WaitingBrowser: OAuthUserAgent, @unchecked Sendable {
    private let lock = NSLock()
    private var started: WindowsOAuthLoopback?
    private var isOpen = false

    var loopback: WindowsOAuthLoopback? { lock.withLock { isOpen ? started : nil } }

    func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving {
        let loopback = try WindowsOAuthLoopback.start(state: state)
        lock.withLock { started = loopback }
        return loopback
    }

    func open(_ url: URL) async -> Bool {
        lock.withLock { isOpen = true }
        return true
    }

    func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool { false }
}

final class WindowsConnectorSignInTests: XCTestCase {
    @MainActor
    func testACalendarSignInThatIsCancelledFreesItsPortAndConnectsNothing() async throws {
        let account = ConnectorRecord(name: "Gmail", slug: "gmail", serverURL: try XCTUnwrap(URL(string: "https://mail.example")),
                                      localService: .gmail, account: "person@example.test")
        for signsInAgain in [false, true] {
            let browser = WaitingBrowser(), credentials = InMemoryConnectorCredentialStore()
            var environment = ConnectorCenter.Environment(
                repository: InMemoryConnectorRepository(records: signsInAgain ? [account] : []), credentials: credentials,
                http: Unreachable(), userAgent: browser, sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1")
            environment.googleBuiltInApp = .init(clientID: "made-up.apps.googleusercontent.com", clientSecret: "made-up")
            let center = ConnectorCenter(environment: environment)
            let signIn = Task { try await center.signInGoogleCalendarUI(account: signsInAgain ? account.id : nil) }
            for _ in 0..<500 where browser.loopback == nil { try await Task.sleep(for: .milliseconds(20)) }
            let port = UInt16(try XCTUnwrap(browser.loopback?.redirectURI.port))
            if signsInAgain { center.cancelConnect(account.id) } else { signIn.cancel() }
            do {
                try await signIn.value
                XCTFail("The sign-in was cancelled")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
            try WindowsOAuthLoopback.start(port: port, state: "next").stop()
            XCTAssertEqual(center.connectors.count, signsInAgain ? 1 : 0)
            XCTAssertTrue(center.calendarAccounts().isEmpty)
            XCTAssertNil(try credentials.load(account.id))
        }
    }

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

    func testAConnectionWithoutWordsDoesNotHoldTheRedirectUp() async throws {
        let loopback = try WindowsOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        let port = try XCTUnwrap(loopback.redirectURI.port)
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        defer { closesocket(silent) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        XCTAssertEqual(inet_pton(AF_INET, "127.0.0.1", &address.sin_addr), 1)
        let connected = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(silent, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(connected, 0)
        let redirect = try XCTUnwrap(URL(string: loopback.redirectURI.absoluteString + "?code=abc&state=xyz"))
        let began = ContinuousClock.now
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: redirect)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(4))
        _ = try await loopback.callback()
        loopback.stop()
        try WindowsOAuthLoopback.start(port: UInt16(port), state: "next").stop()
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
                "Port %@ is in use by another app or by another person signed in to this PC, and this sign-in needs it. "
                    + "Close that app or restart the PC, then try again.",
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
