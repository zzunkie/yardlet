import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class UnifiedWindowTabsRenderingTests: XCTestCase {
    private let size = NSSize(width: 1280, height: 800)

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testTabsOfEveryKindSwitchTheSidebarAndReadTheMailboxOnce() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let place = try await makePlace()
        let model = place.model, labels = { Set(place.host.accessibilityElements().map(\.label)) }
        let quote = MailThreadKey(accountID: MailFixture.work.id, threadID: MailFixture.quoteThread)
        let ci = MailThreadKey(accountID: MailFixture.work.id, threadID: "thread-ci")
        let searchMail = L10n.string("Search mail")

        model.splits.openInNewTab(.mail(quote))
        await place.host.settle(until: { labels().contains(L10n.string("Mail reply")) })
        XCTAssertTrue(labels().contains(searchMail), "the sidebar shows the mail of the mail tab")
        model.splits.openInNewTab(.calendar)
        await place.host.settle(until: { labels().contains { $0.contains("Planning") } })
        XCTAssertFalse(labels().contains(searchMail))
        model.splits.openInNewTab(.notes("Plan.md"))
        await place.host.settle(until: { place.book.selection == "Plan.md" })
        let mailReads = await place.mail.inboxReads, calendarReads = place.calendar.reads

        for item in [WindowItem.session(place.task.id), .mail(quote), .calendar, .mail(quote), .notes("Plan.md")] {
            model.splits.selectTab(item)
            place.host.settle(passes: 6)
            XCTAssertEqual(labels().contains(searchMail), item.section == .mail, "\(item)")
        }
        model.splits.openInNewTab(.mail(ci))
        await place.host.settle(until: { place.window.selection == ci })
        model.splits.selectTab(.mail(quote))
        await place.host.settle(until: { place.window.selection == quote })
        model.splits.selectTab(.session(place.task.id))
        place.host.settle(passes: 10)
        let readsAfter = await place.mail.inboxReads
        XCTAssertEqual(readsAfter, mailReads, "switching mail tabs does not read the inbox again")
        XCTAssertEqual(place.calendar.reads, calendarReads, "a calendar tab out of sight reads nothing")
        XCTAssertEqual(model.splits.tabs.count, 5)

        XCTAssertTrue(place.host.hosting.pressAccessibilityElement(labelled: L10n.string("Calendar (sidebar)")))
        place.host.settle(passes: 6)
        XCTAssertEqual(model.splits.selection, .calendar, "the section goes to its open tab")
        XCTAssertTrue(place.host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
        place.host.settle(passes: 6)
        XCTAssertEqual(model.splits.selection, .mail(quote), "the mail tab used last")

        model.splits.closeTab(.notes("Plan.md"))
        XCTAssertTrue(place.host.hosting.pressAccessibilityElement(labelled: L10n.string("Notes")))
        await place.host.settle(until: { model.splits.selection.section == .notes })
        XCTAssertFalse(model.splits.tabs.contains(.mail(quote)), "without a notes tab the notes open in the current tab")
        XCTAssertEqual(model.splits.tabs.count, 4)

        await place.host.settle(until: { place.book.selection == "Plan.md" })
        place.book.create()
        await place.host.settle(until: { model.splits.selection == .notes(NoteTitle.untitled + ".md") })
        place.book.apply(NSRange(location: 0, length: 0), replacement: "# Trip\n\npassport")
        await place.host.settle(until: { place.book.text.hasPrefix("# Trip") })
        place.book.flush()
        await place.host.settle(until: { model.splits.selection == .notes("Trip.md") })
        XCTAssertEqual(model.splits.tabs.count, 4, "the renamed note keeps its tab")
        place.book.moveToTrash("Trip.md")
        await place.host.settle(until: { model.splits.selection == .notes(nil) })
        model.splits.goBack()
        await place.host.settle(until: { place.book.selection == "Plan.md" })
        model.splits.goForward()
        await place.host.settle(until: { place.book.selection == nil })
        XCTAssertEqual(model.splits.selection, .notes(nil), "going forward to the notes closes the open note")
    }

    private struct Place {
        let model: AppModel
        let host: WindowlessRender.Host<AnyView>
        let mail: FixtureMailTransport
        let calendar: FakeCalendarService
        let book: NoteBook
        let window: MailWindowState
        let task: SessionRecord
    }

    private func makePlace() async throws -> Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-unified-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("UnifiedTabs-\(UUID().uuidString)")))
        let task = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/tmp/cli"),
                                 title: "Login fix")
        let model = AppModel(
            store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            scheduleRepository: InMemoryScheduledTaskRepository(snapshot: ScheduleSnapshot(schedules: [])),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let records = [
            ConnectorRecord(name: "Gmail", slug: "gmail", serverURL: LocalConnectorService.gmail.address,
                            authorization: .oauth, status: .connected, localService: .gmail,
                            account: "dana@acme.example", accountSignInID: UUID()),
            ConnectorRecord(name: "Outlook Calendar", slug: "outlook-calendar",
                            serverURL: LocalConnectorService.outlookCalendar.address, authorization: .oauth,
                            status: .connected, localService: .outlookCalendar, account: "dana@acme.example",
                            accountSignInID: UUID()),
        ]
        model.connectorCenter = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: records), credentials: InMemoryConnectorCredentialStore(),
            http: FakeAppStoreConnect(), userAgent: nil, sha256: MacOAuthUserAgent.sha256, clientVersion: "1"))
        let transports = MailFixture().transports()
        model.mailbox.setEnabled(true)
        model.mailbox.setAccounts(transports.map { ($0.account, $0) })
        await model.mailbox.refresh()
        let calendar = FakeCalendarService(account: CalendarAccount(id: UUID(), provider: .google, address: "dana@acme.example",
                                                                    connectorSlug: "calendar"))
        let today = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: Date())!
        calendar.add(event: "Planning", hour: 10, to: calendar.add("dana@acme.example", isPrimary: true, color: "#4A7BD0"),
                     day: today)
        model.calendar.setEnabled(true)
        model.calendar.setAccounts([(calendar.account, calendar)])
        model.splits.adopt(selection: nil, knownSessionIDs: [task.id], isFinal: true)
        model.splits.activate(.session(task.id))
        let book = try NotesDesignRenderingTests.makeBook(defaults: defaults, notes: ["Plan.md": "Plan"], in: self)
        let window = MailWindowState()
        let host = WindowlessRender.Host(AnyView(YardletWindowPreferences(usesVisualFixture: false) {
            MainWindow(model: model, noteBook: book, mailWindow: window).frame(width: size.width, height: size.height)
                .environment(\._accessibilityReduceMotion, true)
        }.defaultAppStorage(defaults)), size: size, appearance: .light, alpha: 0)
        addTeardownBlock { @MainActor in host.close() }
        host.settle(passes: 10)
        return Place(model: model, host: host, mail: try XCTUnwrap(transports.first), calendar: calendar, book: book,
                     window: window, task: task)
    }
}
