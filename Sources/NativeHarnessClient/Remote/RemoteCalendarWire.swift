import Foundation
import YardletRemote

enum RemoteCalendarWire {
    struct Accounts: Codable, Equatable {
        var accounts: [CalendarAccount]
        var choices: [String: Bool]
        var showsSchedules: Bool
        var timeZone: String? = nil
    }

    struct Call: Codable, Equatable {
        var accountID: UUID
        var calendar: CalendarInfo? = nil
        var from: Date? = nil
        var to: Date? = nil
        var event: CalendarEvent? = nil
        var response: CalendarResponse? = nil
    }

    static let maxRange: TimeInterval = 62 * 86_400

    static func encode<Value: Encodable>(_ value: Value) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data?) throws -> Value {
        guard let data else { throw RemoteError(.badRequest, "Missing data") }
        do { return try JSONDecoder().decode(type, from: data) } catch { throw RemoteError(.badRequest, "Invalid data") }
    }
}

struct RemoteCalendarDays {
    let host: TimeZone
    let here: TimeZone

    func asked(from start: Date, to end: Date) -> (from: Date, to: Date) {
        guard host.identifier != here.identifier else { return (start, end) }
        let more = max(0, min(86_400, (RemoteCalendarWire.maxRange - end.timeIntervalSince(start)) / 2))
        return (start.addingTimeInterval(-more), end.addingTimeInterval(more))
    }

    func shown(_ event: CalendarEvent) -> CalendarEvent { Self.moved(event, from: host, to: here) }

    func sent(_ event: CalendarEvent) -> CalendarEvent { Self.moved(event, from: here, to: host) }

    private static func moved(_ event: CalendarEvent, from: TimeZone, to: TimeZone) -> CalendarEvent {
        guard event.isAllDay, from.identifier != to.identifier else { return event }
        var event = event
        event.start = sameDay(as: event.start, from: from, to: to)
        event.end = sameDay(as: event.end, from: from, to: to)
        return event
    }

    private static func sameDay(as date: Date, from: TimeZone, to: TimeZone) -> Date {
        var there = Calendar(identifier: .gregorian), here = there
        there.timeZone = from
        here.timeZone = to
        var noon = there.dateComponents([.year, .month, .day], from: date)
        noon.hour = 12
        return here.date(from: noon).map(here.startOfDay(for:)) ?? date
    }
}
