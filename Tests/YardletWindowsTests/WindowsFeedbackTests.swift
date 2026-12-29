import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NativeHarnessClient

private final class Posted: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []

    func add(_ request: URLRequest) {
        lock.withLock { bodies.append(request.httpBody ?? Data()) }
    }

    func ids() throws -> [String] {
        try lock.withLock { bodies }.map {
            try XCTUnwrap((JSONSerialization.jsonObject(with: $0) as? [String: Any])?["id"] as? String)
        }
    }
}

@MainActor
final class WindowsFeedbackTests: XCTestCase {
    private func client(answering status: Int, _ posted: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> PrivateFeedbackClient {
        PrivateFeedbackClient(endpoint: URL(string: "https://relay.example.test/v1/feedback")) { request in
            posted(request)
            return (Data(#"{"status":"accepted"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testAReportNamesWindowsAndNothingOfTheComputer() throws {
        XCTAssertEqual(PrivateFeedbackContext.windowsName(.init(majorVersion: 10, minorVersion: 0, patchVersion: 26300)), "Windows 11 (26300)")
        XCTAssertEqual(PrivateFeedbackContext.windowsName(.init(majorVersion: 10, minorVersion: 0, patchVersion: 19045)), "Windows 10 (19045)")
        let context = PrivateFeedbackContext.problem(
            surface: .localTask, harness: .codex, failure: .init(kind: "actionFailed"),
            message: "Could not open C:\\Users\\local\\Private Files\\note.txt")
        XCTAssertEqual(context.includedLines.map(\.label),
                       [L10n.string("App version"), "Windows", L10n.string("Agent"), L10n.string("Screen"), L10n.string("Error")])
        XCTAssertEqual(context.errorSummary, "Could not open <path>")
        let submission = PrivateFeedbackSubmission(id: UUID(), context: context, message: "It stopped", replyTo: nil)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(submission)) as? [String: Any])
        let sent = try XCTUnwrap(object["context"] as? [String: Any])
        XCTAssertEqual(Set(sent.keys), ["app", "surface", "macOS", "harness", "error"])
        XCTAssertTrue((sent["macOS"] as? String)?.hasPrefix("Windows ") == true)
    }

    func testANoteIsSentAndOneThatFailsCanBeSentAgain() async {
        let failing = PrivateFeedbackForm(context: .feedback(surface: .home), client: client(answering: 503))
        failing.message = FeedbackDialog.lines("One\rTwo\r\nThree")
        XCTAssertEqual(failing.message, "One\nTwo\nThree")
        await failing.send()
        XCTAssertEqual(failing.state, .failed(L10n.string("The note could not be sent. Try again later.")))
        XCTAssertTrue(failing.canSend)
        XCTAssertFalse(failing.mayClose())
        XCTAssertTrue(failing.confirmsDiscard)

        let accepted = PrivateFeedbackForm(context: .feedback(surface: .home), client: client(answering: 202))
        accepted.message = "Hi"
        await accepted.send()
        XCTAssertEqual(accepted.state, .sent)
        XCTAssertTrue(accepted.mayClose())
    }

    func testANoteTakenUpAgainIsTheSameNote() async throws {
        let posted = Posted()
        let context = PrivateFeedbackContext.problem(surface: .localTask, harness: .codex, failure: .init(kind: "actionFailed"),
                                                     message: "It broke")
        let left = PrivateFeedbackForm(context: context, client: client(answering: 503) { posted.add($0) })
        left.message = "One"
        left.email = "reader@example.test"
        left.includesErrorSummary = false
        await left.send()
        let again = PrivateFeedbackForm(context: context, client: client(answering: 202) { posted.add($0) })
        again.takeUp(left)
        XCTAssertEqual(again.state, .editing)
        XCTAssertEqual([again.message, again.email], ["One", "reader@example.test"])
        XCTAssertFalse(again.includesErrorSummary)
        await again.send()
        XCTAssertEqual(again.state, .sent)
        let ids = try posted.ids()
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 1)
    }

    func testAWebPageIsNoReceipt() async {
        let form = PrivateFeedbackForm(context: .feedback(surface: .home), client: PrivateFeedbackClient(
            endpoint: URL(string: "https://relay.example.test/v1/feedback")) { request in
                (Data("<html>Sign in</html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        form.message = "Hi"
        await form.send()
        XCTAssertEqual(form.state, .failed(L10n.string("The note could not be sent. Check your connection and try again.")))
        XCTAssertTrue(form.canSend)
    }

    func testABuildWithoutARelaySaysThatItCannotSend() async {
        let form = PrivateFeedbackForm(context: .feedback(surface: .home), client: PrivateFeedbackClient(endpoint: nil) { _ in
            throw URLError(.badURL)
        })
        form.message = "Hi"
        await form.send()
        XCTAssertEqual(form.state, .failed(L10n.string("This build of Yardlet cannot send feedback.")))
    }
}
