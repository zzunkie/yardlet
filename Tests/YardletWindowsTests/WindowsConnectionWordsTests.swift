import Foundation
import FoundationNetworking
import XCTest
@testable import NativeHarnessClient

private struct FailingTransport: ConnectorHTTPTransport {
    let error: URLError
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw error }
}

final class WindowsConnectionWordsTests: XCTestCase {
    private let notFound = L10n.string("The server couldn't be found. Check your internet connection.")

    func testWhatProgramsSayOfTheNetworkIsInTheAppsLanguage() {
        XCTAssertEqual(ConnectionWords.of("error connecting to api.github.com\ncheck your internet connection"), notFound)
        XCTAssertEqual(ConnectionWords.of("Dns Failed: No such host is known. (os error 11001)"), notFound)
        XCTAssertEqual(ConnectionWords.of("dial tcp 1.2.3.4:443: connectex: the target machine actively refused it."),
                       L10n.string("Couldn't connect to the server."))
        XCTAssertEqual(ConnectionWords.of("net/http: TLS handshake timeout"), L10n.string("The server took too long to answer."))
        XCTAssertEqual(ConnectionWords.of("invalid peer certificate: UnknownIssuer"),
                       L10n.string("A secure connection to the server couldn't be made."))
        XCTAssertEqual(ConnectionWords.of("Proxy Authentication Required"), ProxySignIn.words)
        XCTAssertEqual(ConnectionWords.of("(os error 10060)"), L10n.string("The server took too long to answer."))
        XCTAssertEqual(ConnectionWords.of("Post: context deadline exceeded (Client.Timeout exceeded while awaiting headers)"),
                       L10n.string("The server took too long to answer."))
        XCTAssertEqual(ConnectionWords.of("tls: failed to verify certificate: x509: certificate signed by unknown authority"),
                       L10n.string("A secure connection to the server couldn't be made."))
        XCTAssertNil(ConnectionWords.of("no pull requests found"))
    }

    func testAnUpdateCheckThatFailsShowsNoAddress() {
        for told in [#"Json(Error("expected value", line: 1, column: 1))"#,
                     #"Json(Error("EOF while parsing a value", line: 1, column: 0))"#, "expected value at line 1 column 1"] {
            XCTAssertEqual(AppUpdateOutcome.words(for: told), L10n.string("The server's answer couldn't be read."))
        }
        XCTAssertEqual(AppUpdateOutcome.words(for: "There is not enough space on the disk. (os error 112)"),
                       L10n.string("There isn't enough space on the disk."))
        XCTAssertEqual(AppUpdateOutcome.words(for: "IO error: Access is denied. (os error 5)"), WindowsErrorWords.sentence(5))
        XCTAssertEqual(AppUpdateOutcome.words(for: AppUpdateOutcome.missingInformation), L10n.string("The server's answer couldn't be read."))
        for (told, words) in [
            ("Network(Http(StatusCode(403)))", ConnectionWords.status(403)),
            ("Network(Http(StatusCode(503)))", ConnectionWords.status(503)),
            ("Network(Http(StatusCode(407)))", ProxySignIn.words),
            (#"Network(Http(Io(Os { code: 10061, kind: ConnectionRefused, message: "연결하지 못했습니다." })))"#,
             L10n.string("Couldn't connect to the server.")),
            (#"Network(Http(Io(Os { code: 11001, kind: Uncategorized, message: "No such host is known." })))"#,
             L10n.string("The server couldn't be found. Check your internet connection.")),
            (#"Network(Http(Io(Os { code: 10054, kind: ConnectionReset, message: "끊겼습니다." })))"#,
             L10n.string("The connection to the server was lost.")),
            (#"Network(Http(Io(Custom { kind: UnexpectedEof, error: "Peer disconnected" })))"#,
             L10n.string("The connection to the server was lost.")),
            ("Network(Http(Io(Custom { kind: InvalidData, error: InvalidMessage(InvalidContentType) })))",
             L10n.string("A secure connection to the server couldn't be made.")),
            ("Network(Http(Io(Custom { kind: InvalidData, error: InvalidCertificate(UnknownIssuer) })))",
             L10n.string("A secure connection to the server couldn't be made.")),
            ("Network(Http(HostNotFound))", L10n.string("The server couldn't be found. Check your internet connection.")),
            ("Network(Http(Timeout(Global)))", L10n.string("The server took too long to answer.")),
            (#"Io(Os { code: 112, kind: StorageFull, message: "디스크 공간이 부족합니다." })"#,
             L10n.string("There isn't enough space on the disk."))
        ] {
            XCTAssertEqual(AppUpdateOutcome.words(for: told), words, told)
        }
        XCTAssertEqual(AppUpdateOutcome.words(for: #"Checksum did not match for C:\Users\a\b.partial (expected 00, actual 11)"#),
                       L10n.string("The download was damaged. Yardlet tries again later."))
        XCTAssertEqual(AppUpdateOutcome.words(for: AppUpdateOutcome.nothingPublished), L10n.string("No Windows version was found."))
        XCTAssertEqual(AppUpdateOutcome.words(for: "bad reply from https://example.test/a?token=1 (x)"), "bad reply from … (x)")
    }

    func testAWebPageInsteadOfAnAnswerIsNotShown() throws {
        let page = Data("\n<!DOCTYPE html><html><body>Sign in</body></html>".utf8)
        XCTAssertEqual(MCPHTTPClient.excerpt(page), "")
        XCTAssertEqual(MCPHTTPClient.excerpt(Data("<error>no</error>".utf8)), "<error>no</error>")
        XCTAssertThrowsError(try MCPHTTPClient.reply(to: 1, in: page, contentType: "text/html")) {
            XCTAssertEqual($0 as? MCPHTTPError, .webPage)
        }
        XCTAssertEqual(MCPHTTPError.http(status: 502, body: "").errorDescription,
                       L10n.format("The server can't answer right now (HTTP %lld). Try again later.", Int64(502)))
        XCTAssertEqual(GmailAPI.Failure.http(status: 404, message: "").errorDescription,
                       L10n.format("The server refused the request (HTTP %lld).", Int64(404)))
    }

    func testASignInThatNeverReachesTheServerSaysWhy() async throws {
        let server = try XCTUnwrap(URL(string: "https://mcp.example.test/mcp"))
        do {
            _ = try await ConnectorOAuth.discover(serverURL: server, challenge: nil, http: FailingTransport(error: URLError(.cannotFindHost)))
            XCTFail("Nothing answered")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotFindHost)
        }
    }

    func testMailAndProgramErrorsHaveOurSentenceBeforeTheServersWords() {
        XCTAssertEqual(IMAPFailure.refused("[OVERQUOTA] Full").errorDescription,
                       L10n.format("The mail server refused the request: %@", "[OVERQUOTA] Full"))
        XCTAssertEqual(SMTPFailure.refused(code: 552, text: "Too big").errorDescription,
                       L10n.format("The mail server refused the message (%@): %@", "552", "Too big"))
        XCTAssertEqual(MCPStdioError.cannotStart("x").errorDescription, L10n.format("The server could not start: %@", "x"))
        XCTAssertEqual(MCPStdioError.exited("").errorDescription, L10n.string("The server stopped."))
        XCTAssertEqual(MCPStdioError.exited("npm ERR! 404").errorDescription, "npm ERR! 404")
    }

    func testABrokenProxySettingNamesWindowsSettings() {
        XCTAssertEqual(WindowsSystemErrorWords.of(WindowsHTTPTransport.failure(12178) as NSError), ProxySignIn.settingsWords)
    }

    func testAMissingGhIsNamed() {
        XCTAssertEqual(PullRequestCLIProblem.notInstalled.message, L10n.string("Install GitHub CLI (gh) to see checks and reviews."))
        let offline = GitHubCLIOutput(status: 1, output: Data(), errorText: "error connecting to api.github.com")
        XCTAssertEqual(PullRequestCLIProblem.from(offline), .failed(notFound))
        for refusal in [#"GraphQL: Required status check "tls: request timeout" is expected. (mergePullRequest)"#,
                        "HTTP 404: Not Found (https://api.github.com/repos/example-org/certificate-manager)"] {
            let answer = GitHubCLIOutput(status: 1, output: Data(), errorText: refusal)
            XCTAssertEqual(PullRequestCLIProblem.from(answer), .failed(refusal))
        }
    }
}
