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

    func testTheCalendarMarksTodayAndOpensEventsAndRunsInTheNextDesign() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        for appearance in WindowlessRender.Appearance.allCases {
            let (model, defaults) = try makeModel(schedules: schedules())
            model.calendar.setEnabled(true)
            model.calendar.setAccounts(calendars().map { ($0.account, $0) })
            let host = makeHost(model, defaults: defaults, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 10)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Calendar")))
            await host.settle(until: { host.accessibilityElements().contains { $0.label.hasPrefix("Planning") } })
            host.settle(passes: 8)
            let calendar = Calendar.autoupdatingCurrent
            let day = String(calendar.component(.day, from: Date()))
            let badge = try XCTUnwrap(host.frames { $0.hasSuffix(" \(day)") }.first)
            let inner = NSRect(x: badge.maxX - 19, y: badge.midY - 6, width: 13, height: 12)
            let ratio = WindowlessRender.contrast(in: inner, of: try host.capture(), windowHeight: size.height)
            print(String(format: "[contrast] today %@ %.2f:1 in %@", appearance.suffix, ratio, NSStringFromRect(badge)))
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "Today's date reads at \(ratio):1 in \(appearance.suffix)")

            XCTAssertTrue(host.hosting.pressAccessibilityElement { $0.hasPrefix("Planning") })
            await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Hand to an agent…") } })
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Close")))
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Calendar day")))
            await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Runs this day") } })
            XCTAssertTrue(host.accessibilityElements().contains { $0.label.hasPrefix("Nightly report") })
        }
    }

    private func makeHost(_ model: AppModel, defaults: UserDefaults,
                          appearance: WindowlessRender.Appearance) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(YardletWindowPreferences(usesVisualFixture: false) {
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
