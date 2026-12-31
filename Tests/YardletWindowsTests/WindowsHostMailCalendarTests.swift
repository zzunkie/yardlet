import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsHostMailCalendarTests: XCTestCase {
    @MainActor
    private final class MadeUpHost {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var uploaded: [String] = []
        var mailed: [[String]] = []
        var gone: Set<String> = []
        var refusal = RemoteError(.notFound, "An upload is not finished or has expired")
        var answersMail = true
        var sendRefusal: RemoteError?
        var runs = 0
        var offersCalendar = false
        var asked: [String] = []

        init() {
            model.deliver = { [weak self] id, request in await self?.take(id, request) ?? false }
        }

        private func take(_ id: String, _ request: RemoteRequest) -> Bool {
            guard model.isConnected else { return false }
            var response = RemoteResponse(re: id)
            switch request {
            case let .uploadFile(part):
                if let name = part.name { uploaded.append(name) }
                response.received = part.offset + part.data.count
            case let .mail("saveDraft", _, files), let .mail("sendDraft", _, files):
                mailed.append(files)
                guard answersMail else { return true }
                if !gone.isDisjoint(with: files) { response = .failure(id, refusal) }
                if let sendRefusal { response = .failure(id, sendRefusal) }
            case .snapshot where offersCalendar:
                response.hostCalendar = true
                response.scheduledTasks = true
                response.scheduleTimeZone = "America/New_York"
            case .mailCalendarState:
                response.mailCalendarState = RemoteMailCalendarState(calendar: true, mailbox: false, permitted: true)
            case let .calendar(action, _):
                asked.append("calendar \(action)")
                let account = CalendarAccount(id: UUID(), provider: .google, address: "dana@example.com")
                response.data = action == "accounts" ? RemoteCalendarWire.encode(RemoteCalendarWire.Accounts(
                    accounts: [account], choices: [:], showsSchedules: true)) : RemoteCalendarWire.encode([CalendarInfo]())
            case .runScheduledTask:
                runs += 1
                return true
            default: break
            }
            model.handle(.response(response))
            return true
        }

        func connect() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }
        func lose() { model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed"))) }
    }

    private func settle(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }

    private func words(of work: @MainActor () async throws -> Data) async -> String? {
        do { _ = try await work() } catch { return error.localizedDescription }
        return nil
    }

    func testAFileOfADraftGoesUpOnceUntilItChangesOrTheHostLetItGo() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "draft-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "a.txt"), second = folder.appending(path: "b.txt")
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        let host = MadeUpHost()
        host.connect()
        for _ in 0..<2 {
            _ = try await host.model.mailCall("saveDraft", nil, files: [first, second])
            _ = try await host.model.mailCall("inbox", nil)
        }
        XCTAssertEqual(host.uploaded, ["a.txt", "b.txt"])
        XCTAssertEqual(host.mailed.first?.count, 2)
        XCTAssertEqual(host.mailed.first, host.mailed.last)

        try Data("changed".utf8).write(to: second)
        _ = try await host.model.mailCall("saveDraft", nil, files: [first, second])
        XCTAssertEqual(host.uploaded, ["a.txt", "b.txt", "b.txt"])

        var uploads = 3
        for refusal in [host.refusal, RemoteError(.notFound, reason: .upload), RemoteError(.busy)] {
            host.refusal = refusal
            host.gone = Set(host.mailed.last ?? [])
            let calls = host.mailed.count
            _ = try await host.model.mailCall("saveDraft", nil, files: [first, second])
            uploads += 2
            XCTAssertEqual(host.uploaded.count, uploads, "\(refusal)")
            XCTAssertEqual(host.mailed.count, calls + 2, "the call itself was made again too")
            XCTAssertTrue(host.gone.isDisjoint(with: host.mailed.last ?? []))
        }

        host.refusal = RemoteError(.notFound, "No such mail account")
        host.gone = Set(host.mailed.last ?? [])
        let refused = await words { try await host.model.mailCall("saveDraft", nil, files: [first, second]) }
        XCTAssertNotNil(refused)
        XCTAssertEqual(host.uploaded.count, uploads, "an account that is gone doesn't come back with the files")
    }

    func testTooManyFilesAreRefusedBeforeAnyGoesUp() async {
        let host = MadeUpHost()
        host.connect()
        let files = (1...21).map { URL(filePath: "C:/files/\($0).txt") }
        let refusal = await words { try await host.model.mailCall("saveDraft", nil, files: files) }
        XCTAssertEqual(refusal, AttachmentRefusal.tooMany("21.txt", limit: 20).localizedDescription)
        XCTAssertEqual(host.uploaded, [])
    }

    func testAMailWhoseAnswerWasLostMayHaveBeenSent() async throws {
        let host = MadeUpHost()
        let unreached = await words { try await host.model.mailCall("sendDraft", nil) }
        XCTAssertEqual(unreached, L10n.format("Can't reach %@ right now.", "Studio"), "nothing was asked for")
        host.connect()
        host.answersMail = false
        let sending = Task { await words { try await host.model.mailCall("sendDraft", nil) } }
        try await settle { host.mailed.count == 1 }
        host.lose()
        let lost = await sending.value
        XCTAssertEqual(lost, MailFailure.perhapsSent)
    }

    func testADraftThatIsGoneOnTheHostIsKnownAsGone() async throws {
        let host = MadeUpHost()
        host.connect()
        for (code, kind) in [(RemoteErrorCode.notFound, MailFailure.Kind.gone), (.unavailable, .unavailable)] {
            host.sendRefusal = RemoteError(code, "This message is no longer there.", reason: .failed)
            do {
                _ = try await host.model.mailCall("sendDraft", nil)
                XCTFail("sent")
            } catch {
                XCTAssertEqual(error as? MailFailure, MailFailure(kind: kind, message: "This message is no longer there."))
            }
        }
    }

    func testARunWhoseAnswerWasLostMayHaveStarted() async throws {
        let host = MadeUpHost()
        host.model.schedules.runNow("s")
        try await settle { host.model.schedules.starting.isEmpty }
        XCTAssertEqual(host.model.commandError, L10n.format("Can't reach %@ right now.", "Studio"))
        host.connect()
        host.model.schedules.runNow("s")
        try await settle { host.runs == 1 }
        host.lose()
        try await settle { host.model.schedules.starting.isEmpty }
        XCTAssertEqual(host.model.commandError, host.model.mayHaveStarted)
    }

    func testTheHostKeepsADraftsFilesForTheNextSave() async throws {
        let line = try await HostLine(), device = try await line.device(allowing: .mailCalendar)
        let id = UUID().uuidString
        await line.send(.uploadFile(RemoteUploadPart(uploadID: id, name: "a.txt", size: 3, offset: 0, data: Data("one".utf8))),
                        id: "file", on: device)
        try await line.answered("file", on: device)
        for save in ["first", "second"] {
            await line.send(.mail(action: "saveDraft", data: Data("{}".utf8), files: [id]), id: save, on: device)
            let answer = try await line.answered(save, on: device)
            XCTAssertTrue(answer.ok, "\(save): \(String(describing: answer.error))")
        }
        let mailed = await line.bridge.mailed
        XCTAssertEqual(mailed, [["one"], ["one"]])
    }

    private func zone(_ name: String) throws -> TimeZone { try XCTUnwrap(TimeZone(identifier: name)) }

    private func date(_ words: String, in zone: TimeZone) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = words.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        return try XCTUnwrap(calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                                hour: parts[3], minute: parts[4])))
    }

    private func event(from start: Date, to end: Date, isAllDay: Bool) -> CalendarEvent {
        let calendar = CalendarKey(accountID: UUID(), calendarID: "c")
        return CalendarEvent(id: CalendarEventKey(calendar: calendar, eventID: "e"), title: "Day off", start: start, end: end,
                             isAllDay: isAllDay)
    }

    func testAnAllDayEventOfAHostLiesOnItsOwnDaysInAnyTimeZone() throws {
        let names = ["Asia/Seoul", "America/New_York", "America/Los_Angeles", "Europe/Berlin", "UTC", "Pacific/Kiritimati"]
        for host in names {
            for here in names {
                let days = RemoteCalendarDays(host: try zone(host), here: try zone(here))
                for (start, end) in [("2026-12-24 0:0", "2026-12-25 0:0"), ("2026-03-28 0:0", "2026-03-31 0:0")] {
                    let told = event(from: try date(start, in: days.host), to: try date(end, in: days.host), isAllDay: true)
                    let shown = days.shown(told)
                    XCTAssertEqual(shown.start, try date(start, in: days.here), "\(host) \(here)")
                    XCTAssertEqual(shown.end, try date(end, in: days.here), "\(host) \(here)")
                    XCTAssertEqual(days.sent(shown), told)
                    let meeting = event(from: told.start, to: told.end, isAllDay: false)
                    XCTAssertEqual(days.shown(meeting), meeting)
                    let asked = days.asked(from: shown.start, to: shown.end)
                    XCTAssertTrue(asked.from <= told.start && asked.to >= told.end, "\(host) \(here)")
                }
            }
        }
        let far = RemoteCalendarDays(host: try zone("Asia/Seoul"), here: try zone("UTC")), start = Date(timeIntervalSince1970: 0)
        let longest = far.asked(from: start, to: start.addingTimeInterval(RemoteCalendarWire.maxRange - 3_600))
        XCTAssertEqual(longest.to.timeIntervalSince(longest.from), RemoteCalendarWire.maxRange)
    }

    private actor Asked {
        private(set) var calls: [RemoteCalendarWire.Call] = []
        func note(_ call: RemoteCalendarWire.Call) { calls.append(call) }
    }

    func testAnAnswerToAnInvitationNamesTheHostsOwnDays() async throws {
        let host = try zone(TimeZone.current.secondsFromGMT() == 9 * 3_600 ? "America/New_York" : "Asia/Seoul")
        let told = event(from: try date("2026-12-24 0:0", in: host), to: try date("2026-12-25 0:0", in: host), isAllDay: true)
        let asked = Asked()
        let transport = RemoteCalendarTransport(accountID: told.id.calendar.accountID, hostZone: { host }) { action, data in
            await asked.note(try RemoteCalendarWire.decode(RemoteCalendarWire.Call.self, data))
            return action == "events" ? RemoteCalendarWire.encode([told]) : Data("{}".utf8)
        }
        let calendar = CalendarInfo(id: told.id.calendar, name: "Work", serviceName: nil, color: nil, isPrimary: true)
        let start = try date("2026-12-24 0:0", in: .current), end = try date("2026-12-25 0:0", in: .current)
        let shown = try await transport.events(in: calendar, from: start, to: end)
        XCTAssertEqual(shown.map(\.start), [start])
        XCTAssertEqual(shown.map(\.end), [end])
        try await transport.respond(to: try XCTUnwrap(shown.first), .accepted)
        let calls = await asked.calls
        XCTAssertEqual(calls.first?.from, start.addingTimeInterval(-86_400))
        XCTAssertEqual(calls.first?.to, end.addingTimeInterval(86_400))
        XCTAssertEqual(calls.last?.event, told)
    }

    func testAnAllDayEventEndsAtMidnightHereAlsoWhereTheHostsDayBeginsLater() throws {
        let days = RemoteCalendarDays(host: try zone("Africa/Cairo"), here: try zone("Asia/Seoul"))
        var cairo = Calendar(identifier: .gregorian)
        cairo.timeZone = days.host
        let noon = try date("2026-04-24 12:0", in: days.host), end = cairo.startOfDay(for: noon)
        let told = event(from: try date("2026-04-23 0:0", in: days.host), to: end, isAllDay: true), shown = days.shown(told)
        XCTAssertEqual(shown.start, try date("2026-04-23 0:0", in: days.here))
        XCTAssertEqual(shown.end, try date("2026-04-24 0:0", in: days.here))
        XCTAssertEqual(days.sent(shown), told)
    }

    func testAnOlderHostTellsItsTimeZoneBeforeItsEventsAreRead() async throws {
        let host = MadeUpHost()
        host.offersCalendar = true
        host.connect()
        try await settle { host.model.calendar.accounts.count == 1 }
        XCTAssertEqual(host.model.calendarZone, try zone("America/New_York"))
        XCTAssertEqual(host.asked.first, "calendar accounts")
    }

    func testAHostTellsItsTimeZoneWithItsCalendarsOrItsSchedules() throws {
        let model = MadeUpHost().model
        XCTAssertNil(model.calendarZone)
        model.schedules.timeZone = "America/New_York"
        XCTAssertEqual(model.calendarZone, try zone("America/New_York"), "0.11.37 doesn't tell it with its calendars")
        var answer = RemoteResponse(re: "a")
        answer.data = RemoteCalendarWire.encode(RemoteCalendarWire.Accounts(accounts: [], choices: [:], showsSchedules: true,
                                                                            timeZone: "Asia/Seoul"))
        XCTAssertNotNil(model.calendarAccounts(in: answer))
        XCTAssertEqual(model.calendarZone, try zone("Asia/Seoul"))
    }

    func testAHostsRunsStandWhereTheyFallHere() throws {
        let here = try zone("Asia/Seoul"), host = try zone("America/New_York")
        var calendar = Calendar(identifier: .gregorian), there = calendar
        calendar.timeZone = here
        there.timeZone = host
        let created = try date("2026-12-1 0:0", in: here)
        let task = ScheduledTask(name: "Check", prompt: "-", trigger: .weekly(days: [.thursday], time: ScheduleTime(hour: 9, minute: 0)),
                                 destination: ScheduleDestination(harness: .codex), createdAt: created)
        let range = DateInterval(start: try date("2026-12-21 0:0", in: here), end: try date("2026-12-28 0:0", in: here))
        let days = CalendarUpcomingDay.days(of: [], schedules: [task], in: range, now: range.start, calendar: calendar,
                                            schedulesCalendar: there)
        XCTAssertEqual(days, [CalendarUpcomingDay(day: try date("2026-12-24 0:0", in: here),
                                                  items: [.runs(count: 1, from: try date("2026-12-24 23:0", in: here))])])
    }

    func testTheOldestPicturesOfALongThreadAreLeftOut() {
        func message(_ number: Int, _ html: String?) -> MailMessage {
            MailMessage(id: "\(number)", from: MailAddress(name: nil, address: "dana@example.com"), to: [], cc: [], date: Date(),
                        subject: "Photos", snippet: "", text: "", html: html, attachments: [], isDraft: false, isUnread: false)
        }
        let picture = "data:image/png;base64," + String(repeating: "A", count: 1_000)
        let page = "<p>사진</p><img src=\"\(picture)\"><img src=\"\(picture)\">", bare = page.replacingOccurrences(of: picture, with: "cid:")
        let summary = MailThreadSummary(id: MailThreadKey(accountID: UUID(), threadID: "t"), subject: "Photos", senders: [], snippet: "",
                                        date: Date(), messageCount: 3, isUnread: false, isStarred: false, hasAttachments: false, hasDraft: false)
        let thread = MailThread(summary: summary, messages: [message(1, page), message(2, nil), message(3, page)], webURL: nil)
        func shown(_ limit: Int) -> [String?] { MailPictures.fitting(thread, bytes: limit).messages.map(\.html) }
        XCTAssertEqual(shown(10_000), [page, nil, page])
        XCTAssertEqual(shown(3_500), ["<p>사진</p><img src=\"\(picture)\"><img src=\"cid:\">", nil, page])
        XCTAssertEqual(shown(2_500), [bare, nil, page])
        XCTAssertEqual(shown(10), [bare, nil, bare])
    }

    func testAPictureThatTheLineCutOffIsReadOnceTheHostIsBack() async throws {
        let host = MadeUpHost(), copy = URL(filePath: "C:/copies/a.png")
        host.connect()
        host.lose()
        var reads = 0
        let reading = Task {
            await host.model.pictureOnceBack {
                reads += 1
                guard host.model.isConnected else { throw WorkspaceFileError.unreached }
                return copy
            }
        }
        try await settle { reads == 1 }
        host.connect()
        let found = await reading.value
        XCTAssertEqual(found, copy)
        XCTAssertEqual(reads, 2)
        let missing = await host.model.pictureOnceBack { throw WorkspaceFileError.notAFile }
        XCTAssertNil(missing)
    }

    func testAPictureThatCameToNothingIsAskedForAgain() async throws {
        var asked = 0
        let pictures = HostPictures { _ in
            asked += 1
            return asked == 1 ? nil : URL(filePath: "C:/copies/a.png")
        }
        let document = RemoteMarkdownDocument(path: "a.md", workspace: nil)
        let links = ConversationLinks.onHost(document, open: { _ in }, picture: { _ in nil })
        guard case let .file(link) = AnswerPictures.shown("a.png", links: links) else { return XCTFail("no picture") }
        for _ in 0..<3 { _ = await pictures.copy(of: link) }
        XCTAssertEqual(asked, 2)
        XCTAssertNotNil(pictures.loaded(link))
    }
}
