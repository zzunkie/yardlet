import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostAccountsReadingTests: XCTestCase {
    private func makeModel() -> RemoteHostModel {
        RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                        clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
    }

    func testARefusedReadOfTheMailAccountsIsNotAnEmptyMailbox() throws {
        let model = makeModel()
        model.mailbox.accountsReading = .reading
        XCTAssertNil(model.mailAccounts(in: .failure("c1", RemoteError(.rateLimited))))
        XCTAssertEqual(model.mailbox.accountsReading, .refused(L10n.string("Too many requests. Try again in a moment.")))
        XCTAssertNil(model.mailAccounts(in: RemoteResponse(re: "c2")))
        XCTAssertEqual(model.mailbox.accountsReading, .refused(L10n.string("The mailbox's answer could not be read.")))
        var answer = RemoteResponse(re: "c3")
        answer.data = try RemoteMailWire.encode(RemoteMailWire.Accounts(accounts: []))
        XCTAssertEqual(model.mailAccounts(in: answer)?.accounts, [])
        XCTAssertEqual(model.mailbox.accountsReading, .known)
    }

    func testTheCalendarListSaysWhyThereAreNoAccounts() throws {
        let model = makeModel()
        func first() -> CalendarListRail.Row? {
            CalendarListRail.entries(in: model.calendar, window: CalendarWindowState(), schedules: [], now: Date()).first?.row
        }
        XCTAssertEqual(first(), .noAccounts)
        model.calendar.accountsReading = .reading
        XCTAssertEqual(first(), .note(L10n.string("Reading the calendar…")))
        XCTAssertNil(model.calendarAccounts(in: .failure("c1", RemoteError(.rateLimited))))
        XCTAssertEqual(first(), .accountsRefused(L10n.string("Too many requests. Try again in a moment.")))
        var answer = RemoteResponse(re: "c2")
        answer.data = try RemoteCalendarWire.encode(RemoteCalendarWire.Accounts(accounts: [], choices: [:], showsSchedules: true))
        XCTAssertNotNil(model.calendarAccounts(in: answer))
        XCTAssertEqual(first(), .noAccounts)
    }

    func testTryAgainWhileTheComputerIsAwayEndsWithTheReason() async {
        let model = makeModel()
        model.mailbox.accountsReading = .refused("Earlier")
        model.mailbox.readAccountsAgain?()
        XCTAssertEqual(model.mailbox.accountsReading, .reading)
        for _ in 0..<1_000 where model.mailbox.accountsReading == .reading { await Task.yield() }
        XCTAssertEqual(model.mailbox.accountsReading, .refused(L10n.format("Can't reach %@ right now.", "Studio")))
    }
}
