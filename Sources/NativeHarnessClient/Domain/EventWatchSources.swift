import Foundation

struct MailEventAccount: Sendable {
    var transport: any MailAccountTransport
    var address: String
}

struct MailEventSource: EventWatchSource {
    typealias Resolve = @Sendable (_ account: String?) async -> MailEventAccount?

    let resolve: Resolve

    func check(_ spec: EventWatchSpec, mark: String?, now: Date) async throws -> EventWatchCheck {
        guard let account = await resolve(spec.account) else {
            throw EventWatchFailure.unavailable("The mail account is not connected.")
        }
        do {
            guard let mark else { return EventWatchCheck(items: [], mark: try await account.transport.changeCursor()) }
            let changes = try await account.transport.changes(since: mark)
            var items: [EventWatchItem] = []
            let arrived = changes.arrivedThreadIDs
            let limit = EventWatchPolicy.itemsPerCheck
            let room = arrived.count > limit ? limit - 1 : limit
            for threadID in arrived.prefix(room) {
                let thread = try await account.transport.thread(threadID)
                guard let latest = thread.messages.filter({ !$0.isDraft }).max(by: { $0.date < $1.date }),
                      latest.from.address.caseInsensitiveCompare(account.address) != .orderedSame else { continue }
                items.append(EventWatchItem(
                    fingerprint: "mail:\(threadID):\(latest.id)",
                    references: Set([threadID, latest.id, latest.messageID].compactMap { $0 }),
                    title: latest.subject.isEmpty ? thread.summary.subject : latest.subject,
                    detail: "\(latest.from.displayName): \(latest.snippet)", occurredAt: latest.date,
                    link: thread.webURL?.absoluteString))
            }
            if arrived.count > room {
                let more = arrived.count - room
                items.append(EventWatchItem(fingerprint: "mail:more:\(mark):\(changes.cursor)", references: [],
                                            title: "\(more) more mails arrived", detail: "Open the mailbox to read them.",
                                            occurredAt: now))
            }
            return EventWatchCheck(items: items, mark: changes.cursor)
        } catch let failure as MailFailure {
            throw failure.kind == .signInRequired ? EventWatchFailure.signInRequired(failure.message)
                : EventWatchFailure.unavailable(failure.message)
        }
    }
}

struct CalendarEventSource: EventWatchSource {
    typealias Resolve = @Sendable (_ account: String?) async -> (any CalendarAccountTransport)?

    let resolve: Resolve

    func check(_ spec: EventWatchSpec, mark: String?, now: Date) async throws -> EventWatchCheck {
        guard let transport = await resolve(spec.account) else {
            throw EventWatchFailure.unavailable("The calendar account is not connected.")
        }
        do {
            let start = now.addingTimeInterval(-EventWatchPolicy.calendarLookBack)
            let end = now.addingTimeInterval(EventWatchPolicy.calendarLookAhead)
            var items: [EventWatchItem] = []
            for calendar in try await transport.calendars() {
                for event in try await transport.events(in: calendar, from: start, to: end) {
                    items.append(Self.item(event))
                }
            }
            return EventWatchCheck(items: items)
        } catch let failure as CalendarFailure {
            throw failure.kind == .signInRequired ? EventWatchFailure.signInRequired(failure.message)
                : EventWatchFailure.unavailable(failure.message)
        }
    }

    static func item(_ event: CalendarEvent) -> EventWatchItem {
        let occurrence = event.id.occurrence.map { String($0.timeIntervalSince1970) } ?? ""
        let people = event.attendees.map { "\($0.email ?? $0.name ?? ""):\($0.response?.rawValue ?? "")" }.sorted()
        let shape = [event.title, String(event.start.timeIntervalSince1970), String(event.end.timeIntervalSince1970),
                     event.location ?? "", event.response?.rawValue ?? ""] + people
        let id = event.id.calendar.calendarID + "/" + event.id.eventID + "/" + occurrence
        let formatter = ISO8601DateFormatter()
        return EventWatchItem(fingerprint: "calendar:\(id):\(BotContentHash.of(shape.joined(separator: "\u{1F}")))",
                              references: [event.id.eventID], title: event.title,
                              detail: formatter.string(from: event.start) + (event.location.map { ", " + $0 } ?? ""),
                              occurredAt: event.start, link: event.webURL?.absoluteString)
    }
}
