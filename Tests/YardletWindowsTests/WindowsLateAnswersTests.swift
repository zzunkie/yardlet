import Foundation
import FoundationNetworking
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLateAnswersTests: XCTestCase {
    private let account = CalendarAccount(id: UUID(), provider: .google, address: "dana@example.com")
    private let day = DateInterval(start: Date(timeIntervalSince1970: 1_790_002_800), duration: 86_400)

    private func waitUntil(_ holds: @MainActor () async -> Bool) async throws {
        for _ in 0..<500 {
            if await holds() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("It took too long")
    }

    private func center(_ service: HeldCalendars, hiding hidden: [String]) async throws -> CalendarCenter {
        let center = CalendarCenter(defaults: nil)
        center.setEnabled(true)
        center.adopt(choices: Dictionary(uniqueKeysWithValues: hidden.map { ("\(account.id.uuidString) \($0)", false) }),
                     showsSchedules: true)
        center.setAccounts([(account, service)])
        center.show(day, for: UUID())
        return center
    }

    private func titles(_ center: CalendarCenter) -> [String] { center.events(in: day).map(\.title).sorted() }

    private func info(_ name: String, in center: CalendarCenter) throws -> CalendarInfo {
        try XCTUnwrap(center.calendars.first { $0.name == name })
    }

    func testTwoCalendarsShownAtOnceBothKeepTheirEvents() async throws {
        let service = HeldCalendars(accountID: account.id, names: ["a", "b", "c"], start: day.start)
        let center = try await center(service, hiding: ["a", "b"])
        try await waitUntil { titles(center) == ["c"] && center.loading.isEmpty }
        await service.hold(["a", "b"])
        center.setShown(true, for: try info("a", in: center))
        center.setShown(true, for: try info("b", in: center))
        try await waitUntil { await service.waiting == ["a", "b"] }
        await service.release("a")
        try await waitUntil { titles(center) == ["a", "c"] }
        let invitation = try XCTUnwrap(center.events(in: day).first { $0.title == "a" })
        try await center.respond(to: invitation, .accepted)
        await service.release("b")
        try await waitUntil { titles(center) == ["a", "b", "c"] }
        XCTAssertEqual(center.events(in: day).first { $0.title == "a" }?.response, .accepted)
    }

    func testACalendarShownDuringTheFirstReadIsReadToo() async throws {
        let service = HeldCalendars(accountID: account.id, names: ["a", "c"], start: day.start)
        await service.hold(["c"])
        let center = try await center(service, hiding: ["a"])
        try await waitUntil { await service.waiting == ["c"] }
        center.setShown(true, for: try info("a", in: center))
        await service.release("c")
        try await waitUntil { titles(center) == ["a", "c"] && center.loading.isEmpty }
    }

    func testAnAnswerGivenDuringARefreshStays() async throws {
        let service = HeldCalendars(accountID: account.id, names: ["c"], start: day.start)
        let center = try await center(service, hiding: [])
        try await waitUntil { titles(center) == ["c"] && center.loading.isEmpty }
        await service.hold(["c"])
        let refresh = Task { await center.refresh() }
        try await waitUntil { await service.waiting == ["c"] }
        try await center.respond(to: try XCTUnwrap(center.events(in: day).first), .declined)
        await service.release("c")
        await refresh.value
        XCTAssertEqual(center.events(in: day).map(\.response), [.declined])
    }

    func testAFailedRegistrySearchIsAskedAgain() async {
        let http = CountingRefusal()
        let registry = MCPRegistryDirectory(client: MCPRegistryClient(http: http))
        await registry.search("notion")
        let first = await http.asked
        XCTAssertGreaterThan(first, 0)
        guard case .failed = registry.searchPhase else { return XCTFail("It must say that it failed") }
        await registry.search("notion")
        let second = await http.asked
        XCTAssertGreaterThan(second, first)
    }

    func testComingBackToFoundWordsEndsTheWait() async throws {
        let http = CountingRefusal(waits: true)
        let registry = MCPRegistryDirectory(client: MCPRegistryClient(http: http))
        registry.show([], search: ("notion", []))
        let other = Task { await registry.search("linear") }
        try await waitUntil { registry.searchPhase == .loading }
        other.cancel()
        await other.value
        await registry.search("notion")
        XCTAssertEqual(registry.searchPhase, .loaded)
    }
}

private actor CountingRefusal: ConnectorHTTPTransport {
    private(set) var asked = 0
    private let waits: Bool

    init(waits: Bool = false) { self.waits = waits }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        asked += 1
        if waits { try await Task.sleep(for: .seconds(30)) }
        throw URLError(.notConnectedToInternet)
    }
}

private actor HeldCalendars: CalendarAccountTransport {
    private let accountID: UUID
    private let names: [String]
    private let start: Date
    private var held: Set<String> = []
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]

    init(accountID: UUID, names: [String], start: Date) {
        self.accountID = accountID
        self.names = names
        self.start = start
    }

    var waiting: Set<String> { Set(waiters.keys) }

    func hold(_ names: Set<String>) { held = names }

    func release(_ name: String) {
        held.remove(name)
        waiters.removeValue(forKey: name)?.resume()
    }

    func calendars() async throws -> [CalendarInfo] {
        names.map { CalendarInfo(id: CalendarKey(accountID: accountID, calendarID: $0), name: $0) }
    }

    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
        if held.contains(calendar.name) { await withCheckedContinuation { waiters[calendar.name] = $0 } }
        return [CalendarEvent(id: CalendarEventKey(calendar: calendar.id, eventID: calendar.name), title: calendar.name,
                              start: self.start.addingTimeInterval(3_600), end: self.start.addingTimeInterval(7_200),
                              isAllDay: false, response: .needsAction)]
    }

    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {}
}
