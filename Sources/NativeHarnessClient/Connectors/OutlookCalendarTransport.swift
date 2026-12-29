import Foundation
import YardletAgentTools

struct OutlookCalendarAPI: Sendable {
    let graph: GraphAPI

    static let utc = TimeZone(identifier: "UTC")!
    static let fields = "id,subject,start,end,isAllDay,location,organizer,attendees,isOnlineMeeting,onlineMeeting,"
        + "showAs,responseStatus,isOrganizer,isCancelled,webLink,bodyPreview,seriesMasterId,type,categories"

    func calendars() async throws -> ToolJSON {
        try await graph.get(["me", "calendars"], [URLQueryItem(name: "$top", value: "100")])
    }

    func calendarView(calendarID: String?, from start: Date, to end: Date, top: Int) async throws -> ToolJSON {
        var path = ["me", "calendarView"]
        if let calendarID { path = ["me", "calendars", try GraphAPI.segment(calendarID), "calendarView"] }
        return try await graph.get(path, [
            URLQueryItem(name: "startDateTime", value: CalendarTime.rfc3339(start, in: Self.utc)),
            URLQueryItem(name: "endDateTime", value: CalendarTime.rfc3339(end, in: Self.utc)),
            URLQueryItem(name: "$orderby", value: "start/dateTime"),
            URLQueryItem(name: "$top", value: String(top)),
            URLQueryItem(name: "$select", value: Self.fields)
        ], headers: Self.prefer())
    }

    func page(_ link: String) async throws -> ToolJSON {
        try await graph.get(page: link, headers: Self.prefer())
    }

    func respond(eventID: String, status: String, comment: String?, sendResponse: Bool) async throws {
        let action = switch status {
        case "accepted": "accept"
        case "declined": "decline"
        case "tentative": "tentativelyAccept"
        default: throw ConnectorToolArguments.Problem.invalid("responseStatus is accepted, declined, or tentative.")
        }
        var body: [String: ToolJSON] = ["sendResponse": .bool(sendResponse)]
        if let comment { body["comment"] = .string(comment) }
        _ = try await graph.post(["me", "events", try GraphAPI.segment(eventID), action], .object(body))
    }

    static func prefer(body: Bool = false) -> [String: String] {
        ["Prefer": "outlook.timezone=\"UTC\"" + (body ? ", outlook.body-content-type=\"text\"" : "")]
    }

    static func utcTime(_ date: Date) -> ToolJSON {
        .object(["dateTime": .string(String(CalendarTime.rfc3339(date, in: utc).prefix(19))), "timeZone": .string("UTC")])
    }

    static func instant(_ value: ToolJSON?) -> Date? {
        guard let text = value?["dateTime"]?.stringValue, text.count >= 19 else { return nil }
        let zone = value?["timeZone"]?.stringValue.flatMap(TimeZone.init(identifier:)) ?? utc
        return CalendarTime.parse(String(text.prefix(19)), in: zone)?.date
    }
}

struct OutlookCalendarTransport: CalendarAccountTransport {
    let api: OutlookCalendarAPI
    let account: CalendarAccount
    var timeZone: @Sendable () -> TimeZone = { .current }

    static let pageLimit = 4
    static let pageSize = 250

    func calendars() async throws -> [CalendarInfo] {
        var list = try await api.calendars()
        var calendars: [CalendarInfo] = []
        for page in 0..<Self.pageLimit {
            calendars += (list["value"]?.arrayValue ?? []).compactMap { item in
                guard let id = item["id"]?.stringValue else { return nil }
                let color = item["hexColor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                return CalendarInfo(id: CalendarKey(accountID: account.id, calendarID: id), name: item["name"]?.stringValue ?? "",
                                    color: color, isPrimary: item["isDefaultCalendar"] == .bool(true))
            }
            guard page + 1 < Self.pageLimit, let next = list["@odata.nextLink"]?.stringValue else { break }
            list = try await api.page(next)
        }
        return calendars.filter(\.isPrimary) + calendars.filter { !$0.isPrimary }
    }

    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
        var list = try await api.calendarView(calendarID: calendar.id.calendarID, from: start, to: end, top: Self.pageSize)
        let zone = timeZone()
        var events: [CalendarEvent] = []
        for page in 0..<Self.pageLimit {
            events += (list["value"]?.arrayValue ?? []).compactMap { Self.event($0, in: calendar.id, zone: zone) }
            guard page + 1 < Self.pageLimit, let next = list["@odata.nextLink"]?.stringValue else { break }
            list = try await api.page(next)
        }
        return events
    }

    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {
        try await api.respond(eventID: event.id.eventID, status: response.rawValue, comment: nil, sendResponse: true)
    }

    static func event(_ json: ToolJSON, in calendar: CalendarKey, zone: TimeZone) -> CalendarEvent? {
        guard let id = json["id"]?.stringValue, json["isCancelled"] != .bool(true),
              var start = OutlookCalendarAPI.instant(json["start"]),
              var end = OutlookCalendarAPI.instant(json["end"]) else { return nil }
        let isAllDay = json["isAllDay"] == .bool(true)
        if isAllDay {
            start = day(start, in: zone)
            end = day(end, in: zone)
        }
        let notes = json["bodyPreview"]?.stringValue.flatMap { $0.isEmpty ? nil : String($0.prefix(CalendarEvent.notesLimit)) }
        return CalendarEvent(
            id: CalendarEventKey(calendar: calendar, eventID: id),
            title: json["subject"]?.stringValue ?? "",
            start: start, end: max(end, start), isAllDay: isAllDay,
            location: json["location"]?["displayName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            notes: notes,
            organizer: json["organizer"].flatMap { person($0, response: nil) },
            attendees: (json["attendees"]?.arrayValue ?? []).filter { $0["type"]?.stringValue != "resource" }
                .compactMap { person($0, response: $0["status"]?["response"]) },
            response: json["isOrganizer"] == .bool(true) ? nil : response(json["responseStatus"]?["response"]),
            conferenceURL: json["onlineMeeting"]?["joinUrl"]?.stringValue.flatMap(URL.init(string:)),
            webURL: json["webLink"]?.stringValue.flatMap(URL.init(string:)))
    }

    private static func person(_ json: ToolJSON, response answer: ToolJSON?) -> CalendarPerson? {
        guard let address = json["emailAddress"] else { return nil }
        let name = address["name"]?.stringValue
        return CalendarPerson(name: name?.isEmpty == false ? name : nil, email: address["address"]?.stringValue,
                              response: response(answer))
    }

    private static func response(_ value: ToolJSON?) -> CalendarResponse? {
        switch value?.stringValue {
        case "accepted": .accepted
        case "declined": .declined
        case "tentativelyAccepted": .tentative
        case "notResponded": .needsAction
        default: nil
        }
    }

    private static func day(_ instant: Date, in zone: TimeZone) -> Date {
        CalendarTime.parse(CalendarTime.dateString(instant, in: OutlookCalendarAPI.utc), in: zone)?.date ?? instant
    }
}

struct OutlookCalendarInviter: BotInviteSending {
    let api: OutlookCalendarAPI

    func invite(_ invitation: BotInvitation) async throws -> String? {
        let format = ISO8601DateFormatter()
        format.timeZone = OutlookCalendarAPI.utc
        format.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        func moment(_ date: Date) -> ToolJSON {
            .object(["dateTime": .string(format.string(from: date)), "timeZone": .string("UTC")])
        }
        var event: [String: ToolJSON] = [
            "subject": .string(invitation.title),
            "body": .object(["contentType": .string("text"), "content": .string(invitation.notes)]),
            "start": moment(invitation.start),
            "end": moment(invitation.end),
            "attendees": .array(invitation.attendees.map {
                .object(["emailAddress": .object(["address": .string(BotDraftContent.address($0))]), "type": .string("required")])
            })
        ]
        if let location = invitation.location { event["location"] = .object(["displayName": .string(location)]) }
        return try await api.graph.post(["me", "events"], .object(event))["id"]?.stringValue
    }
}
