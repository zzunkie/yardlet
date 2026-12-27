import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

private final class DayGraph: ConnectorHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var zone = TimeZone(secondsFromGMT: 0)

    var current: TimeZone { lock.withLock { zone ?? .current } }
    func move(to seconds: Int) { lock.withLock { zone = TimeZone(secondsFromGMT: seconds) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        func time(_ day: String) -> ToolJSON {
            .object(["dateTime": .string("\(day)T00:00:00.0000000"), "timeZone": .string("UTC")])
        }
        let answer = ToolJSON.object(["value": .array([.object([
            "id": .string("e1"), "subject": .string("Day off"), "isAllDay": .bool(true),
            "start": time("2026-12-24"), "end": time("2026-12-25"),
        ])])])
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONEncoder().encode(answer), response)
    }
}

final class WindowsCalendarZoneTests: XCTestCase {
    func testAnAllDayEventFollowsTheZoneTheComputerIsMovedTo() async throws {
        let graph = DayGraph()
        let account = CalendarAccount(id: UUID(), provider: .outlook, address: "dana@example.com")
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: graph, now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        let base = try XCTUnwrap(URL(string: "https://graph.example.com/v1.0/"))
        let transport = OutlookCalendarTransport(api: OutlookCalendarAPI(graph: GraphAPI(base: base, session: session)),
                                                 account: account, timeZone: { graph.current })
        let calendar = CalendarInfo(id: CalendarKey(accountID: account.id, calendarID: "c1"), name: "Work", serviceName: nil,
                                    color: nil, isPrimary: true, isShownByDefault: true)
        let before = try await transport.events(in: calendar, from: .distantPast, to: .distantFuture).first?.start
        graph.move(to: 9 * 3_600)
        let after = try await transport.events(in: calendar, from: .distantPast, to: .distantFuture).first?.start
        XCTAssertEqual(try XCTUnwrap(before).timeIntervalSince(try XCTUnwrap(after)), 9 * 3_600)
    }
}
