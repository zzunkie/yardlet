import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailCalendarDesignRenderingTests: XCTestCase {
    private let size = NSSize(width: 1280, height: 800)

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testMailReadsWithAReplyBarAndWritesInTheNextDesign() async throws {
        let trigger = L10n.format("Mail reply to %@", MailFixture.haneul.displayName)
        for isOn in [true, false] {
            NewDesign.isOn = isOn
            ThemeResolution.invalidate()
            for appearance in isOn ? WindowlessRender.Appearance.allCases : [.light] {
                let (model, defaults) = try makeModel(schedules: [])
                let transports = MailFixture().transports()
                model.mailbox.setEnabled(true)
                model.mailbox.setAccounts(transports.map { ($0.account, $0) })
                await model.mailbox.refresh()
                let host = makeHost(model, defaults: defaults, appearance: appearance)
                defer { host.close() }
                host.settle(passes: 10)
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
                let row = { host.accessibilityElements().first { $0.label.hasPrefix(MailFixture.haneul.displayName) } }
                await host.settle(until: { row() != nil })
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: try XCTUnwrap(row()).label))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Mail reply") } })
                host.settle(passes: 8)
                let labels = Set(host.accessibilityElements().map(\.label))
                guard isOn else {
                    XCTAssertFalse(labels.contains(trigger), "The reply bar stays out of the current design")
                    continue
                }
                for label in [trigger, L10n.string("Ask an agent"), L10n.string("Mail reply all"), L10n.string("Mail forward"),
                              L10n.string("Archive"), L10n.string("New message")] {
                    XCTAssertTrue(labels.contains(label), "\(label) in \(appearance.suffix)")
                }
                let capture = try host.capture()
                let frame = try XCTUnwrap(host.frames(labelled: trigger).first)
                let ratio = WindowlessRender.contrast(in: frame.insetBy(dx: 0, dy: 2), of: capture, windowHeight: size.height)
                print(String(format: "[contrast] reply bar %@ %.2f:1", appearance.suffix, ratio))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "The reply bar reads at \(ratio):1 in \(appearance.suffix)")

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail reply")))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Mail field to") } })
                XCTAssertTrue(host.accessibilityElements().contains { $0.label == L10n.string("Send") })
                XCTAssertTrue(host.accessibilityElements().contains { $0.label == L10n.string("Close and keep as draft") })
            }
        }
    }

    func testMailToolsShareTheTitleRowAndLeaveWithTheMailWhenTheBrowserCoversIt() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let mailbox = MailboxCenter(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailTools"))))
        mailbox.setEnabled(true)
        mailbox.setAccounts(MailFixture().transports().map { ($0.account, $0) })
        await mailbox.refresh()
        let window = MailWindowState()
        window.write(.new, account: try XCTUnwrap(mailbox.accounts.first), center: mailbox)
        let area = MailPanelArea()
        let tools = MailDesignTools(center: mailbox, window: window, actions: MailActions(), onNewMessage: {})
        let size = NSSize(width: 960, height: 600)
        let host = WindowlessRender.Host(MailPanelProbe(area: area, tools: tools), size: size, alpha: 0)
        defer { host.close() }
        await host.settle(until: { !host.frames(labelled: L10n.string("Send")).isEmpty })
        host.settle(passes: 6)
        let title = try XCTUnwrap(host.frames(labelled: MailPanelProbe.title).first)
        let row = NSRect(x: 0, y: size.height - ParityTheme.titleBarHeight,
                         width: size.width - CGFloat(TaskWorkspaceSizes.defaultPanelWidth), height: ParityTheme.titleBarHeight)
        for label in [L10n.string("Send"), L10n.string("Attach files…"), L10n.string("Discard message")] {
            let frame = try XCTUnwrap(host.frames(labelled: label).first, label)
            XCTAssertGreaterThanOrEqual(frame.minX, title.maxX, "\(label) stays clear of the title")
            XCTAssertLessThanOrEqual(frame.maxX, row.maxX + 1, "\(label) stays in the mail's part of the row")
        }

        area.preferences.isExpanded = true
        await host.settle(until: { host.frames(labelled: L10n.string("Send")).isEmpty })
        XCTAssertTrue(host.frames(labelled: L10n.string("Discard message")).isEmpty)
    }

    func testTheCalendarMarksTodayAndOpensEventsAndRunsInTheNextDesign() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let size = NSSize(width: 900, height: 700)
        let calendar = Calendar.autoupdatingCurrent
        let week = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: Date()))
        let names = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }
            .map { CalendarDesignDays.dayName($0, calendar: calendar) }
        let todayName = CalendarDesignDays.dayName(Date(), calendar: calendar)
        for appearance in WindowlessRender.Appearance.allCases {
            let (model, defaults) = try makeModel(schedules: schedules())
            model.calendar.setEnabled(true)
            model.calendar.setAccounts(calendars().map { ($0.account, $0) })
            let host = makeHost(model, defaults: defaults, appearance: appearance, size: size)
            defer { host.close() }
            host.settle(passes: 10)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Calendar")))
            await host.settle(until: { host.accessibilityElements().contains { $0.label.hasPrefix("Planning") } })
            host.settle(passes: 8)
            XCTAssertTrue(host.hosting.pressAccessibilityElement { $0.hasPrefix("Planning") })
            await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Hand to an agent…") } })
            host.settle(passes: 6)
            let close = try XCTUnwrap(host.frames(labelled: L10n.string("Close")).first)
            XCTAssertLessThanOrEqual(close.maxX, size.width, "The event's close button stays in the window")
            let columns = try names.map { try XCTUnwrap(host.frames(labelled: $0).first, $0) }
            let step = (columns[6].midX - columns[0].midX) / 6
            for (left, right) in zip(columns, columns.dropFirst()) {
                XCTAssertEqual(right.midX - left.midX, step, accuracy: 0.5, "Day names keep to their columns")
            }
            XCTAssertLessThanOrEqual(columns[6].midX + step / 2, close.minX, "The week ends before the event opens")
            let name = try XCTUnwrap(host.frames(labelled: todayName).first)
            let column = NSRect(x: name.midX - step / 2, y: name.minY, width: step, height: name.height)
            let card = try XCTUnwrap(host.frames { $0.hasPrefix("Planning") }.first { $0.minX > columns[0].minX - step })
            let inner = NSRect(x: name.midX - 5, y: name.minY + 5, width: 10, height: 12)
            let ratio = WindowlessRender.contrast(in: inner, of: try host.capture(), windowHeight: size.height)
            print(String(format: "[contrast] today %@ %.2f:1", appearance.suffix, ratio))
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "Today's date reads at \(ratio):1 in \(appearance.suffix)")
            XCTAssertGreaterThanOrEqual(card.minX, column.minX - 0.5, "The event sits in its day's column")
            XCTAssertLessThanOrEqual(card.maxX, column.maxX + 0.5, "The event sits in its day's column")
            let detail = NSRect(x: card.minX + 8, y: card.minY + 4, width: card.width - 12, height: card.height / 2 - 6)
            let selected = WindowlessRender.contrast(in: detail, of: try host.capture(), windowHeight: size.height)
            print(String(format: "[contrast] selected event %@ %.2f:1", appearance.suffix, selected))
            XCTAssertGreaterThanOrEqual(selected, 4.5, "A chosen event's time reads at \(selected):1 in \(appearance.suffix)")

            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Close")))
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Calendar day")))
            await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Runs this day") } })
            XCTAssertTrue(host.accessibilityElements().contains { $0.label.hasPrefix("Nightly report") })
        }
    }

    func testAChosenRunReadsOnItsPlate() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        for appearance in WindowlessRender.Appearance.allCases {
            let size = NSSize(width: 320, height: 60)
            let host = WindowlessRender.Host(
                CalendarDesignRunRow(time: "9:00", symbol: "clock", title: "Nightly report", isPast: true, isHighlighted: true) {}
                    .padding(14).frame(width: size.width, height: size.height).background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme),
                size: size, appearance: appearance, alpha: 0)
            defer { host.close() }
            host.settle(passes: 6)
            let row = NSRect(x: 26, y: 18, width: 268, height: 24)
            let ratio = WindowlessRender.contrast(in: row, of: try host.capture(), windowHeight: size.height)
            print(String(format: "[contrast] chosen run %@ %.2f:1", appearance.suffix, ratio))
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "A chosen past run reads at \(ratio):1 in \(appearance.suffix)")
        }
    }

    private func makeHost(_ model: AppModel, defaults: UserDefaults, appearance: WindowlessRender.Appearance,
                          size: NSSize? = nil) -> WindowlessRender.Host<AnyView> {
        let size = size ?? self.size
        return WindowlessRender.Host(AnyView(YardletWindowPreferences(usesVisualFixture: false) {
            MainWindow(model: model).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
        }.defaultAppStorage(defaults)), size: size, appearance: appearance, alpha: 0)
    }

    private func calendars() -> [FakeCalendarService] {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.dateInterval(of: .day, for: Date())!
        let work = FakeCalendarService(account: CalendarAccount(id: UUID(), provider: .google, address: "dana@acme.example",
                                                                connectorSlug: "calendar"))
        let key = work.add("dana@acme.example", isPrimary: true, color: "#4A7BD0")
        work.add(event: "Planning", hour: 10, to: key, day: today, response: .needsAction,
                 conference: URL(string: "https://meet.google.com/abc-defg-hij"))
        return [work]
    }

    private func schedules() -> [ScheduledTask] {
        let today = Calendar.autoupdatingCurrent.startOfDay(for: Date())
        return [ScheduledTask(name: "Nightly report", prompt: "-", trigger: .once(today.addingTimeInterval(23.5 * 3_600)),
                              destination: ScheduleDestination(harness: .claudeCode),
                              createdAt: Date().addingTimeInterval(-86_400))]
    }

    private func makeModel(schedules: [ScheduledTask]) throws -> (AppModel, UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-design-places-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("DesignPlaces-\(UUID().uuidString)")))
        let model = AppModel(
            store: SessionStore(sessions: [], repository: InMemorySessionRepository(sessions: [])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            scheduleRepository: InMemoryScheduledTaskRepository(snapshot: ScheduleSnapshot(schedules: schedules)),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        guard NewDesign.isOn else { return (model, defaults) }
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
        return (model, defaults)
    }
}

@MainActor @Observable
private final class MailPanelArea {
    var preferences = TaskWorkspacePreferences()
}

private struct MailPanelProbe: View {
    static let title = "Mail probe title"
    @Bindable var area: MailPanelArea
    let tools: MailDesignTools

    var body: some View {
        MailDesignWorkspace(header: TaskAreaHeader(height: ParityTheme.titleBarHeight, isTitleBar: true, content: AnyView(
            HStack(spacing: 8) {
                Color.clear.frame(width: 240)
                Text(Self.title).lineLimit(1)
                    .accessibilityElement(children: .ignore).accessibilityLabel(Self.title)
                WindowDragRegion().frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12))), tools: tools) { _ in
            TaskWorkspaceLayout(showsTrailing: true, showsTerminal: false, preferences: $area.preferences,
                                onReturnToChat: {}, chat: { Color.white }, rail: { EmptyView() },
                                trailing: { Color.gray }, bottom: { EmptyView() })
        }
    }
}
