import Foundation
import YardletRemote

extension RemoteHostModel {
    func readMailCalendarState() async {
        mailCalendarReads += 1
        let read = mailCalendarReads
        guard offersHostCalendar || offersHostMail, isConnected else {
            if !offersHostCalendar && !offersHostMail {
                mailCalendarState = nil
                calendar.setEnabled(false)
                mailbox.setEnabled(false)
            }
            accountsStayUnread(Self.notConnected)
            return
        }
        let answer = await response(to: .mailCalendarState(watching: true))
        guard read == mailCalendarReads else { return }
        guard answer.ok, let state = answer.mailCalendarState else { return accountsStayUnread(answer.error) }
        mailCalendarState = state
        await followHostCalendar()
        guard read == mailCalendarReads else { return }
        await followHostMail()
    }

    func readAccountsAgain() {
        if mailbox.accountsReading != .known { mailbox.accountsReading = .reading }
        if calendar.accountsReading != .known { calendar.accountsReading = .reading }
        Task { await readMailCalendarState() }
    }

    private func accountsStayUnread(_ error: RemoteError?) {
        let reason = Self.message(for: error, host: name)
        if mailbox.accountsReading == .reading { mailbox.accountsReading = .refused(reason) }
        if calendar.accountsReading == .reading { calendar.accountsReading = .refused(reason) }
    }

    private func followHostCalendar() async {
        guard offersHostCalendar, let state = mailCalendarState, state.calendar else {
            calendar.setEnabled(false)
            return
        }
        if !calendar.isEnabled || !state.permitted || calendar.accountsReading != .known { calendar.accountsReading = .reading }
        calendar.setEnabled(true)
        guard state.permitted else {
            if !calendar.accounts.isEmpty { calendar.setAccounts([]) }
            return
        }
        let current = mailCalendarReads
        let answer = await response(to: .calendar(action: "accounts", data: nil))
        guard current == mailCalendarReads, calendar.isEnabled, let read = calendarAccounts(in: answer) else { return }
        if calendar.accounts.isEmpty { calendar.adopt(choices: read.choices, showsSchedules: read.showsSchedules) }
        let missed = missedCalendar
        missedCalendar = false
        guard read.accounts != calendar.accounts else {
            if missed { Task { await calendar.refresh() } }
            return
        }
        let zone: @Sendable () async -> TimeZone? = { [weak self] in await self?.calendarZone }
        calendar.setAccounts(read.accounts.map { account in
            (account, RemoteCalendarTransport(accountID: account.id, hostZone: zone) { [weak self] action, data in
                guard let self else { throw CalendarFailure(kind: .unavailable, message: "") }
                return try await self.calendarCall(action, data)
            })
        })
    }

    func calendarAccounts(in answer: RemoteResponse) -> RemoteCalendarWire.Accounts? {
        guard answer.ok, let read = try? RemoteCalendarWire.decode(RemoteCalendarWire.Accounts.self, answer.data) else {
            calendar.accountsReading = .refused(answer.ok ? L10n.string("The calendar's answer could not be read.")
                : Self.message(for: answer.error, host: name))
            return nil
        }
        calendar.accountsReading = .known
        toldCalendarZone = read.timeZone
        return read
    }

    var calendarZone: TimeZone? { (toldCalendarZone ?? schedules.timeZone).flatMap { TimeZone(identifier: $0) } }

    var needsMailCalendarPermission: Bool { mailCalendarState.map { !$0.permitted } ?? false }

    func calendarCall(_ action: String, _ data: Data?) async throws -> Data {
        let answer = await response(to: .calendar(action: action, data: data))
        if answer.ok { return answer.data ?? Data() }
        if answer.error == Self.notConnected { missedCalendar = true }
        switch answer.error?.reason {
        case .signIn?:
            throw CalendarFailure(kind: .signInRequired,
                                  message: L10n.format("Sign in to this account again in %@'s Settings › Connectors.", name))
        case .failed?:
            throw CalendarFailure(kind: .unavailable, message: answer.error?.message ?? "")
        default:
            throw CalendarFailure(kind: .unavailable, message: Self.message(for: answer.error, host: name))
        }
    }
}

struct RemoteCalendarTransport: CalendarAccountTransport {
    let accountID: UUID
    var hostZone: @Sendable () async -> TimeZone? = { nil }
    let call: @Sendable (String, Data?) async throws -> Data

    func calendars() async throws -> [CalendarInfo] {
        try decode([CalendarInfo].self, try await call("calendars", RemoteCalendarWire.encode(RemoteCalendarWire.Call(accountID: accountID))))
    }

    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
        let days = await zones(), asked = days.asked(from: start, to: end)
        let arguments = RemoteCalendarWire.Call(accountID: accountID, calendar: calendar, from: asked.from, to: asked.to)
        return try decode([CalendarEvent].self, try await call("events", RemoteCalendarWire.encode(arguments))).map(days.shown)
    }

    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {
        let arguments = RemoteCalendarWire.Call(accountID: accountID, event: await zones().sent(event), response: response)
        _ = try await call("respond", RemoteCalendarWire.encode(arguments))
    }

    private func zones() async -> RemoteCalendarDays {
        RemoteCalendarDays(host: await hostZone() ?? .current, here: .current)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        do { return try RemoteCalendarWire.decode(type, data) } catch {
            throw CalendarFailure(kind: .unavailable, message: L10n.string("The calendar's answer could not be read."))
        }
    }
}
