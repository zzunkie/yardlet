import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NewSidebarRenderTests: XCTestCase {
    private static let widths: [(name: String, width: CGFloat)] = [("normal", 1280), ("narrow", 900)]

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    private func model(_ sessions: [SessionRecord], defaults: UserDefaults, root: URL) -> AppModel {
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil },
            sessionTitleRetryCount: 0,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        return model
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-new-sidebar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "Yardlet"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func marked(in folder: URL) -> [SessionRecord] {
        let cli = URL(filePath: "/usr/bin/true")
        func task(_ harness: HarnessKind, _ title: String, _ status: SessionStatus = .ready, unread: Bool = false) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: cli, title: title, status: status,
                          hasUnreadUpdate: unread)
        }
        return [task(.codex, "Login delay fix"), task(.claudeCode, "Release prep", .running),
                task(.openCode, "Hackathon coordination", .waitingForApproval), task(.codex, "Sign the installer", .failed),
                task(.claudeCode, "Compare hotels", unread: true), task(.codex, "Career notes")]
    }

    func testACalendarShownBeforeItIsReadFillsInOnceReadingStarts() async throws {
        let center = CalendarCenter(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewSidebarCalendar"))))
        let service = FakeCalendarService(account: CalendarAccount(id: UUID(), provider: .google, address: "person@example.test",
                                                                   connectorSlug: "calendar"))
        let today = try XCTUnwrap(Calendar.autoupdatingCurrent.dateInterval(of: .day, for: Date()))
        service.add(event: "Standup", hour: 10, to: service.add("Work", isPrimary: true), day: today)
        let window = CalendarWindowState()
        let host = WindowlessRender.Host(
            CalendarWorkspace(center: center, window: window, schedules: [], titleBar: { $0 }, onOpenSchedule: { _ in },
                              showsList: false, onAskAgent: { _, _ in }),
            size: NSSize(width: 900, height: 600), alpha: 0)
        defer { host.close() }
        host.settle()
        center.setEnabled(true)
        center.setAccounts([(service.account, service)])
        await host.settle(until: { center.events(in: window.range).contains { $0.title == "Standup" } })
        XCTAssertTrue(center.events(in: window.range).contains { $0.title == "Standup" })
    }

    func testARememberedMailFolderOpensOnceItsFoldersArrive() async throws {
        NewDesign.isOn = true
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewSidebarMailFolder")))
        let spam = MailboxSelection.folder(accountID: MailFixture.work.id, folderID: "SPAM")
        var memory = SidebarTabMemory()
        memory.remember(spam)
        defaults.set(memory.data, forKey: SidebarTabMemory.key)
        defaults.set(true, forKey: SidebarTabReading.mailOpenedKey)
        let transport = try XCTUnwrap(MailFixture().transports().first { $0.account.id == MailFixture.work.id })
        let mailbox = MailboxCenter(defaults: defaults)
        let mail = MailWindowState()
        let host = WindowlessRender.Host(
            Color.clear.keepsSidebarTabs(section: .mail, mail: mail, calendar: CalendarWindowState(), mailbox: mailbox,
                                         hide: { _ in }).defaultAppStorage(defaults),
            size: NSSize(width: 200, height: 200), alpha: 0)
        defer { host.close() }
        host.settle()
        mailbox.setEnabled(true)
        mailbox.setAccounts([(transport.account, transport)])
        host.settle()
        await mailbox.refresh()
        await host.settle(until: { !mailbox.threads(for: spam).isEmpty })
        XCTAssertEqual(mail.mailbox, spam)
        XCTAssertFalse(mailbox.threads(for: spam).isEmpty, "The remembered folder is read once its account's folders arrive")
    }

    func testTheSidebarToolsStayOnTheFloatingPlateAtEveryScale() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let inset = DesignMetrics.sidebarInset
        let activity = ActivityViewToggle(isOn: false, needsAttention: false, toggle: {})
        for width in [SidebarWidth.minimum, SidebarWidth.standard] {
            for scale in [1.0, 1.25, 1.5, 1.75, 1.75 * 1.08] as [CGFloat] {
                let size = NSSize(width: width + inset * 2, height: 200)
                let host = WindowlessRender.Host(
                    VStack(spacing: 0) {
                        TitleBarSidebarPart(isSidebarVisible: true, width: width, onToggleSidebar: {}, onNewTask: {},
                                            activityToggle: activity)
                        Spacer(minLength: 0)
                    }
                    .frame(width: width)
                    .designSidePlate()
                    .padding(inset)
                    .environment(\.yardletInterfaceScale, scale)
                    .environment(\._accessibilityReduceMotion, true),
                    size: size, appearance: .light, alpha: 0)
                defer { host.close() }
                host.settle(passes: 8)
                let plate = CGRect(x: inset, y: inset, width: width, height: size.height - inset * 2)
                let shape = RoundedRectangle(cornerRadius: DesignMetrics.sidebarRadius, style: .continuous).path(in: plate).cgPath
                let named = "\(Int(width)) at \(scale)x"
                let lead = try XCTUnwrap(host.frames(labelled: activity.accessibilityLabel).first, named)
                XCTAssertGreaterThanOrEqual(lead.minX, inset + NewTitleBarMetrics.trafficLights - DesignMetrics.sidebarInset - 0.5,
                                            "The tools clear the window buttons, \(named)")
                let last = try XCTUnwrap(host.frames(labelled: L10n.string("Hide sidebar")).first, named)
                XCTAssertGreaterThanOrEqual(plate.maxX - last.maxX, NewTitleBarMetrics.insideToolTrailing - 0.5, named)
                for label in [activity.accessibilityLabel, L10n.string("New task"), L10n.string("Hide sidebar")] {
                    let frame = try XCTUnwrap(host.frames(labelled: label).first, "\(label), \(named)")
                    for step in 0..<24 {
                        let angle = Double(step) / 24 * 2 * .pi
                        let point = CGPoint(x: frame.midX + cos(angle) * (frame.width / 2 + 1),
                                            y: frame.midY + sin(angle) * (frame.height / 2 + 1))
                        XCTAssertTrue(shape.contains(point), "\(label) leaves the plate at \(point), \(named)")
                    }
                }
            }
        }
    }

    func testTheNewSidebarDraws() throws {
        guard let output = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHOTS"].map({ URL(filePath: $0) }) else {
            throw XCTSkip("Set YARDLET_DESIGN_SHOTS to a folder to draw the sidebar")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = ProcessInfo.processInfo.environment["YARDLET_SHOT_LANGUAGE"] ?? "en"
        let root = try folder()
        let sessions = marked(in: root.appending(path: "Yardlet"))
        for isOn in [true, false] {
            NewDesign.isOn = isOn
            ThemeResolution.invalidate()
            for tab in isOn ? SidebarTab.allCases : [.tasks] {
                let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewSidebarRender")))
                let model = model(sessions, defaults: defaults, root: root)
                model.splits.activate(.session(sessions[0].id))
                switch tab {
                case .tasks: break
                case .mail: model.splits.activate(.mail(nil))
                case .calendar: model.splits.activate(.calendar)
                case .notes: model.splits.activate(.notes(nil))
                }
                for (widthName, width) in Self.widths {
                    for appearance in WindowlessRender.Appearance.allCases {
                        let size = NSSize(width: width, height: 720)
                        let host = WindowlessRender.Host(
                            YardletWindowPreferences(usesVisualFixture: false) {
                                MainWindow(model: model)
                                    .frame(width: size.width, height: size.height)
                                    .environment(\.colorScheme, appearance.colorScheme)
                                    .environment(\._accessibilityReduceMotion, true)
                            }.defaultAppStorage(defaults), size: size, appearance: appearance, alpha: 0)
                        defer { host.close() }
                        host.settle(passes: 14)
                        let name = "\(isOn ? "on" : "off")-\(tab.rawValue)-\(language)-\(widthName)-\(appearance.suffix).png"
                        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: name))
                    }
                }
            }
        }
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let cli = URL(filePath: "/usr/bin/true")
        for harness in [HarnessKind.codex, .claudeCode] {
            for checked in harness == .codex ? [false, true] : [false] {
                var confirmation = TaskDeleteConfirmation(session: SessionRecord(
                    harness: harness, workspaceURL: root, runtimeExecutableURL: cli, title: "Login delay fix"))
                confirmation.deletesProviderCopy = checked
                for appearance in WindowlessRender.Appearance.allCases {
                    let host = WindowlessRender.Host(
                        TaskDeleteDialog(confirmation: confirmation, onCancel: {}, onDelete: { _, _ in })
                            .environment(\.colorScheme, appearance.colorScheme),
                        size: NSSize(width: 400, height: 240), appearance: appearance, alpha: 0)
                    defer { host.close() }
                    host.settle()
                    let name = "delete-\(harness.rawValue)\(checked ? "-checked" : "")-\(language)-\(appearance.suffix).png"
                    try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: name))
                }
            }
        }
    }

    func testBenchmarkTheNewSidebarAgainstTheCurrentOne() async throws {
        guard ProcessInfo.processInfo.environment["NHC_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set NHC_PERF_BENCH=1 to compare the sidebars")
        }
        let root = try folder()
        let workspace = root.appending(path: "Yardlet")
        let now = Date()
        let sessions = (0..<1_000).map { index in
            SessionRecord(harness: index.isMultiple(of: 2) ? .codex : .claudeCode, workspaceURL: workspace,
                          runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Task \(index)",
                          updatedAt: now.addingTimeInterval(-Double(index) * 60), hasUnreadUpdate: index.isMultiple(of: 7))
        }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }
        let size = NSSize(width: 1280, height: 760)
        for isOn in [false, true] {
            NewDesign.isOn = isOn
            ThemeResolution.invalidate()
            let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewSidebarBench")))
            let model = model(sessions, defaults: defaults, root: root)
            model.splits.activate(.session(sessions[0].id))
            let begin = cpu()
            let host = WindowlessRender.Host(
                YardletWindowPreferences(usesVisualFixture: false) {
                    MainWindow(model: model).frame(width: size.width, height: size.height)
                }.defaultAppStorage(defaults), size: size, appearance: .light, alpha: 0)
            host.settle(passes: 6, interval: 0.016)
            let firstDraw = cpu() - begin
            ViewBodyCensus.isEnabled = true
            ViewBodyCensus.reset()
            var steps: [Double] = []
            for step in 0..<20 {
                let start = cpu()
                try await model.store.updateSession(id: sessions[step * 3 + 1].id, status: step.isMultiple(of: 2) ? .running : .ready)
                host.settle(passes: 3, interval: 0.016)
                steps.append(cpu() - start)
            }
            let windows = ViewBodyCensus[.mainWindow], rows = ViewBodyCensus[.sidebarRow]
            ViewBodyCensus.isEnabled = false
            ViewBodyCensus.reset()
            host.close()
            let sorted = steps.sorted()
            print(String(format: "[new-sidebar] %@: first draw %.1f ms; 20 state changes: median %.2f ms, p95 %.2f ms; "
                         + "window bodies %d, rows drawn %d", isOn ? "on" : "off", firstDraw, sorted[10], sorted[18], windows, rows))
        }
    }
}
