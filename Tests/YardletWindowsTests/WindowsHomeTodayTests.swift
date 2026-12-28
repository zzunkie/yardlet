import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

private actor CountedCalendar: CalendarAccountTransport {
    private let listed: CalendarInfo
    private let kept: [CalendarEvent]
    private(set) var reads = 0

    init(listed: CalendarInfo, kept: [CalendarEvent]) {
        self.listed = listed
        self.kept = kept
    }

    func calendars() async throws -> [CalendarInfo] { [listed] }
    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
        reads += 1
        return kept
    }
    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {}
}

@MainActor
final class WindowsHomeTodayTests: XCTestCase {
    private let account = CalendarAccount(id: UUID(), provider: .google, address: "dana@example.com")
    private let now = Date(timeIntervalSince1970: 1_790_002_800)
    private let accent = ThemeRGB(red: 0, green: 95, blue: 184)

    private func host() -> RemoteHostModel {
        RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                        clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
    }

    private func read(_ today: HomeToday, isAllowed: Bool = true) -> HomeToday.Reading {
        today.read(now: now, accent: accent, isDark: false, isAllowed: isAllowed)
    }

    func testAHostWithoutMailAndCalendarShowsNeither() {
        let host = host(), today = HomeToday(mailbox: host.mailbox, calendar: host.calendar)
        let reading = read(today)
        XCTAssertNil(reading.day)
        XCTAssertNil(reading.calendar)
        XCTAssertEqual(reading.mail, [])

        host.calendar.setEnabled(true)
        XCTAssertNotNil(read(today).calendar)
        XCTAssertNil(read(today, isAllowed: false).calendar)
        XCTAssertNil(read(today, isAllowed: false).day)
    }

    func testTheHostsDayIsReadOnceWhileItIsShown() async throws {
        let key = CalendarKey(accountID: account.id, calendarID: "Work")
        let info = CalendarInfo(id: key, name: "Work", color: "#28A046", isPrimary: true, isShownByDefault: true)
        let event = CalendarEvent(id: CalendarEventKey(calendar: key, eventID: "1"), title: "Lunch", start: now,
                                  end: now.addingTimeInterval(1_800), isAllDay: false, response: nil)
        let transport = CountedCalendar(listed: info, kept: [event])
        let host = host(), today = HomeToday(mailbox: host.mailbox, calendar: host.calendar)
        host.calendar.setEnabled(true)
        host.calendar.setAccounts([(account, transport)])
        let day = try XCTUnwrap(read(today).day)
        today.show(day)
        today.show(day)
        for _ in 0..<200 where read(today).calendar?.events.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
        let calendar = try XCTUnwrap(read(today).calendar)
        XCTAssertEqual(calendar.events.map(\.title), ["Lunch"])
        XCTAssertEqual(calendar.color(of: event), ThemeRGB("#28A046"))
        today.show(nil)
        today.show(day)
        let reads = await transport.reads
        XCTAssertEqual(reads, 1)
        today.show(nil)
    }
}
