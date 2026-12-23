#if DEBUG
import Foundation
import Observation

@MainActor
enum StandInCalendar {
    private struct Contents: Decodable {
        var account: CalendarAccount
        var calendars: [CalendarInfo]
        var events: [CalendarEvent]
    }

    private struct Transport: CalendarAccountTransport {
        let contents: Contents

        func calendars() async throws -> [CalendarInfo] { contents.calendars }

        func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
            contents.events.filter { $0.id.calendar == calendar.id && $0.start < end && $0.end > start }
        }

        func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {
            await QAEventLog.shared.write("stand-in calendar: \(event.id.eventID) \(response.rawValue)")
        }
    }

    static func follow(_ center: CalendarCenter) {
        guard QABackground.isOn, let file = ProcessInfo.processInfo.environment["YARDLET_CALENDAR_QA_FILE"],
              let data = try? Data(contentsOf: URL(filePath: file)) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            show(try decoder.decode([Contents].self, from: data), in: center)
        } catch {
            QAEventLog.shared.write("stand-in calendar: \(error)")
        }
    }

    private static func show(_ contents: [Contents], in center: CalendarCenter) {
        let isEnabled = withObservationTracking { center.isEnabled } onChange: {
            Task { @MainActor in show(contents, in: center) }
        }
        guard isEnabled else { return }
        center.setAccounts(contents.map { ($0.account, Transport(contents: $0)) })
    }
}
#endif
