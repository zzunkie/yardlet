import AppKit
@preconcurrency import IOSurface
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailboxRenderingTests: XCTestCase {
    func testTheMailboxListsEveryInboxAndOpensAThread() async throws {
        let model = try makeWindowModel()
        let fixture = MailFixture()
        let directory = try WindowlessRender.directory("mailbox-qa")
        for size in [NSSize(width: 1280, height: 800), NSSize(width: 920, height: 680)] {
            for appearance in WindowlessRender.Appearance.allCases {
                let transports = fixture.transports()
                model.mailbox.setEnabled(true)
                model.mailbox.setAccounts(transports.map { ($0.account, $0) })
                await model.mailbox.refresh()
                let host = WindowlessRender.Host(MainWindow(model: model)
                    .environment(\.colorScheme, appearance.colorScheme)
                    .frame(width: size.width, height: size.height), size: size, appearance: appearance)
                defer { host.close() }
                host.settle()
                let name = "\(Int(size.width))-\(appearance.suffix).png"

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
                let quoteRow = { host.accessibilityElements().first { $0.label.hasPrefix(MailFixture.haneul.displayName) } }
                await host.settle(until: { quoteRow() != nil })
                XCTAssertTrue(host.accessibilityElements().contains { $0.label == L10n.string("Search tasks") },
                              "The task sidebar stays visible when Mail is selected")
                host.settle(passes: 6)
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "list-\(name)"))

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: try XCTUnwrap(quoteRow()).label))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") } })
                host.settle(passes: 6)
                let gmail = try XCTUnwrap(transports.first)
                try await waitUntil { await gmail.changes.contains { $0.0 == MailFixture.quoteThread && $0.1 == .read(true) } }
                await host.settle(until: { quoteRow()?.value.contains(L10n.string("Unread")) == false })
                host.settle(passes: 4)
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "thread-\(name)"))

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail reply")))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Mail field to") } })
                host.settle(passes: 6)
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "compose-\(name)"))
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Close and keep as draft")))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") } })
                let drafts = await gmail.drafts
                XCTAssertTrue(drafts.isEmpty, "A reply closed as it was opened leaves no draft")

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Ask an agent")))
                let draft = { model.composerDrafts.home.text }
                await host.settle(until: { draft().contains(MailFixture.quoteThread) })
                XCTAssertTrue(draft().contains("견적서 회신 부탁드립니다") && draft().contains("gmail_get_thread"), draft())
                XCTAssertFalse(draft().contains("수정본을 첨부합니다"), "The message's words stay out of the prompt")
                host.settle(passes: 6)
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "handoff-\(name)"))
                model.composerDrafts.home.text = ""
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Mailboxes") } })

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mailboxes")))
                let labelsRow = { host.accessibilityElements().contains { $0.label == "거래처" } }
                await host.settle(until: { host.accessibilityElements().contains { $0.label == MailFixture.work.address } })
                host.settle(passes: 6)
                XCTAssertFalse(labelsRow(), "Each account starts folded")
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "folders-folded-\(name)"))
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: MailFixture.work.address))
                await host.settle(until: labelsRow)
                host.settle(passes: 6)
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "folders-\(name)"))

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail spam")))
                let spamRow = { host.accessibilityElements().first { $0.label == "보안 센터" } }
                await host.settle(until: { spamRow() != nil })
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: "보안 센터"))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Not spam") } })
                host.settle(passes: 6)
                XCTAssertFalse(host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") },
                               "Spam is not handed to an agent")
                try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "spam-\(name)"))
                host.close()
            }
        }
    }

    func testAnIMAPAccountShowsItsMessagesAndFolders() async throws {
        let model = try makeWindowModel()
        let directory = try WindowlessRender.directory("mailbox-qa")
        let size = NSSize(width: 1280, height: 800)
        for appearance in WindowlessRender.Appearance.allCases {
            let state = FakeMailState()
            let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
            let id = UUID()
            let account = MailAccount(id: id, address: "dana@naver.com", provider: .imap, connectorSlug: "mail",
                                      service: L10n.string("Naver Mail"))
            let naver = try XCTUnwrap(MailServerPreset.preset(id: "naver"))
            let session = IMAPMailSession(id: id, address: account.address, settings: naver.settings(for: account.address),
                                          credentials: InMemoryConnectorCredentialStore([id: .password("correct horse")]),
                                          sockets: opener)
            model.mailbox.setEnabled(true)
            model.mailbox.setAccounts([(account, IMAPMailTransport(session: session, account: account))])
            await model.mailbox.refresh()
            let host = WindowlessRender.Host(MainWindow(model: model)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height), size: size, appearance: appearance)
            defer { host.close() }
            host.settle()

            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
            let row = { host.accessibilityElements().first { $0.label.hasPrefix("김철수") } }
            await host.settle(until: { row() != nil })
            host.settle(passes: 6)
            try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "imap-list-\(appearance.suffix).png"))

            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: try XCTUnwrap(row()).label))
            await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") } })
            host.settle(passes: 6)
            let labels = host.accessibilityElements().map(\.label)
            XCTAssertFalse(labels.contains(L10n.string("Open in Gmail")) || labels.contains(L10n.string("Open in Outlook")),
                           "An IMAP message has no web address to open")
            try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "imap-thread-\(appearance.suffix).png"))

            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mailboxes")))
            await host.settle(until: { host.accessibilityElements().contains { $0.label == "거래처" } })
            host.settle(passes: 6)
            XCTAssertTrue(host.accessibilityElements().contains { $0.label == "임시보관함" })
            try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "imap-folders-\(appearance.suffix).png"))
            host.close()
        }
    }

    private final class StandInHost: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        func send(_ command: BrowserHostCommand) {
            sent.append(command)
            if case .requestClose(let tab) = command {
                DispatchQueue.main.async { self.eventHandler?(.closed(tab: tab)) }
            }
        }
        func terminate() {}

        func load(_ tab: BrowserTabID, _ url: String, title: String) {
            eventHandler?(.loading(tab: tab, isLoading: true, canGoBack: false, canGoForward: false))
            eventHandler?(.address(tab: tab, url: url))
            eventHandler?(.title(tab: tab, title: title))
            eventHandler?(.loading(tab: tab, isLoading: false, canGoBack: false, canGoForward: false))
        }
    }

    func testALinkInMailOpensInTheMailboxsOwnPanelBesideTheThread() async throws {
        var standIn: StandInHost?
        let client = BrowserHostClient(idleGrace: .seconds(60)) {
            let host = StandInHost()
            standIn = host
            return host
        }
        let task = SessionRecord(harness: .claudeCode, workspaceURL: FileManager.default.temporaryDirectory,
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Fix the sign-in screen")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxLinks")))
        let model = try makeWindowModel(sessions: [task], defaults: defaults, browserClient: client)
        let fixture = MailFixture()
        let directory = try WindowlessRender.directory("mailbox-qa")
        let quote = "https://vendor.example/quotes/Q-2611"
        let panel = { model.taskWorkspaces.mail }
        for size in [NSSize(width: 1280, height: 800), NSSize(width: 920, height: 680)] {
            for appearance in WindowlessRender.Appearance.allCases {
                model.splits.activate(.session(task.id))
                let transports = fixture.transports()
                model.mailbox.setEnabled(true)
                model.mailbox.setAccounts(transports.map { ($0.account, $0) })
                await model.mailbox.refresh()
                let host = WindowlessRender.Host(MainWindow(model: model)
                    .environment(\.colorScheme, appearance.colorScheme)
                    .frame(width: size.width, height: size.height), size: size, appearance: appearance)
                defer { host.close() }
                host.settle()
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
                let quoteRow = { host.accessibilityElements().first { $0.label.hasPrefix(MailFixture.haneul.displayName) } }
                await host.settle(until: { quoteRow() != nil })
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: try XCTUnwrap(quoteRow()).label))
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") } })

                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Open in Gmail")))
                let original = try XCTUnwrap(TaskSurfaceNavigationProjection.browserKeys(in: panel().panels).first)
                await host.settle(until: { client.tab(key: original, forSession: TaskWorkspaceStore.mailID) != nil })
                model.openMailLink(try XCTUnwrap(URL(string: quote)), elsewhere: { XCTFail("\($0) went elsewhere") })
                let keys = TaskSurfaceNavigationProjection.browserKeys(in: panel().panels)
                XCTAssertEqual(keys.map { panel().browserTabs.tab($0)?.address }, ["https://mail.example/thread/thread-quote", quote])
                let shown = try XCTUnwrap(keys.last)
                XCTAssertEqual(TaskSurfaceNavigationProjection.browserKey(inTab: panel().panels.trailingSurfaceID), shown)
                await host.settle(until: { client.tab(key: shown, forSession: TaskWorkspaceStore.mailID) != nil })
                let tab = try XCTUnwrap(client.tab(key: shown, forSession: TaskWorkspaceStore.mailID))
                try XCTUnwrap(standIn).load(tab.id, quote, title: "견적서 Q-2611 · Vendor Example")
                host.settle(passes: 10)
                let page = try XCTUnwrap(Self.browserView(in: host.hosting))
                Self.showQuotePage(in: page)
                host.settle(passes: 4)

                let taskPanel = model.taskWorkspaces.state(for: task.id)
                XCTAssertTrue(TaskSurfaceNavigationProjection.browserKeys(in: taskPanel.panels).isEmpty)
                XCTAssertTrue(client.tabs(forSession: task.id).isEmpty)
                XCTAssertTrue(TaskSurfaceNavigationProjection.browserKeys(in: model.taskWorkspaces.draft.panels).isEmpty)
                XCTAssertTrue(host.accessibilityElements().contains { $0.label == L10n.string("Ask an agent") },
                              "the thread stays beside the panel")
                try WindowlessRender.writePNG(host.capture().bitmap,
                                              to: directory.appending(path: "link-\(Int(size.width))-\(appearance.suffix).png"))
                panel().closeSidePanelTabs(panel().panels.trailingTabs)
                await host.settle(until: { panel().panels.trailingTabs.isEmpty })
                host.close()
            }
        }

        model.openMailLink(try XCTUnwrap(URL(string: quote)), elsewhere: { XCTFail("\($0) went elsewhere") })
        let key = try XCTUnwrap(TaskSurfaceNavigationProjection.browserKeys(in: panel().panels).first)
        _ = try panel().openBrowserEngineTab(key, viewport: .offscreenDefault)
        XCTAssertEqual(client.tabs(forSession: TaskWorkspaceStore.mailID).count, 1)
        defaults.set(false, forKey: MailboxPreference.key)
        model.followMailbox(defaults: defaults)
        XCTAssertTrue(client.tabs(forSession: TaskWorkspaceStore.mailID).isEmpty)
        XCTAssertNil(model.taskWorkspaces.loadedState(for: TaskWorkspaceStore.mailID))
    }

    private static func browserView(in view: NSView) -> BrowserHostView? {
        if let view = view as? BrowserHostView { return view }
        return view.subviews.lazy.compactMap(browserView(in:)).first
    }

    private static func showQuotePage(in view: BrowserHostView) {
        let scale = view.window?.backingScaleFactor ?? 2
        let width = Int(view.bounds.width * scale), height = Int(view.bounds.height * scale)
        guard width > 0, height > 0, let surface = IOSurfaceCreate([
            kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: 0x4247_5241
        ] as CFDictionary) else { return XCTFail("no surface for \(view.bounds)") }
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        guard let context = CGContext(
            data: IOSurfaceGetBaseAddress(surface), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: IOSurfaceGetBytesPerRow(surface), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        let pageWidth = view.bounds.width
        func text(_ string: String, _ point: NSPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) {
            NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                            .foregroundColor: color]).draw(at: point)
        }
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: pageWidth, height: view.bounds.height).fill()
        NSColor(red: 0.09, green: 0.32, blue: 0.29, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: pageWidth, height: 52).fill()
        text("Vendor Example", NSPoint(x: 20, y: 16), size: 15, color: .white, weight: .semibold)
        text("견적서 Q-2611", NSPoint(x: 28, y: 84), size: 22, color: .black, weight: .semibold)
        text("연간 유지보수 · 모니터링 포함 · 수정본 v3", NSPoint(x: 28, y: 118), size: 13, color: .darkGray)
        NSColor(white: 0.88, alpha: 1).setFill()
        NSRect(x: 28, y: 148, width: pageWidth - 56, height: 1).fill()
        for (index, row) in [("유지보수 (12개월)", "₩ 9,600,000"), ("모니터링", "₩ 1,200,000"),
                             ("합계 (VAT 별도)", "₩ 10,800,000")].enumerated() {
            let y = 164 + CGFloat(index) * 30
            text(row.0, NSPoint(x: 28, y: y), size: 13, color: .black, weight: index == 2 ? .semibold : .regular)
            let amount = NSAttributedString(string: row.1, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: index == 2 ? .semibold : .regular)])
            amount.draw(at: NSPoint(x: pageWidth - 28 - amount.size().width, y: y))
        }
        NSColor(red: 0.09, green: 0.32, blue: 0.29, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 28, y: 270, width: 132, height: 36), xRadius: 6, yRadius: 6).fill()
        text("견적 승인", NSPoint(x: 66, y: 279), size: 14, color: .white, weight: .semibold)
        context.flush()
        view.frameDisplay.show(BrowserFrame(layer: .view, surface: 1, pixelWidth: width, pixelHeight: height,
                                            sequence: 1, paintedAt: DispatchTime.now().uptimeNanoseconds,
                                            source: "software"), surface: surface)
    }

    private func makeWindowModel(sessions: [SessionRecord] = [], defaults given: UserDefaults? = nil,
                                 browserClient: BrowserHostClient? = nil) throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-mailbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try given ?? XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxShell")))
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults, keyPrefix: "history."),
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false,
            browserClient: { browserClient })
        addTeardownBlock { await model.shutdown() }
        return model
    }
}

struct MailFixture {
    static let work = MailAccount(id: UUID(uuidString: "6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E01")!,
                                  address: "dana@acme.example", provider: .gmail, connectorSlug: "gmail")
    static let personal = MailAccount(id: UUID(uuidString: "6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E02")!,
                                      address: "dana.park@example.com", provider: .gmail, connectorSlug: "gmail_dana_park")
    static let me = MailAddress(name: "Dana Park", address: "dana@acme.example")
    static let haneul = MailAddress(name: "김하늘", address: "haneul@vendor.example")
    static let quoteThread = "thread-quote"

    func transports() -> [FixtureMailTransport] {
        let spam = [
            single(Self.work.id, "thread-spam-1", from: MailAddress(name: "보안 센터", address: "security@acme-verify.example"),
                   date: at(daysAgo: 0, hour: 11, minute: 3), subject: "[긴급] 24시간 안에 계정을 확인하세요",
                   text: "아래 링크에서 계정을 확인하지 않으면 메일 사용이 중지됩니다.", isUnread: true),
            single(Self.work.id, "thread-spam-2", from: MailAddress(name: "Lucky Draw", address: "win@prize.example"),
                   date: at(daysAgo: 2, hour: 4, minute: 50), subject: "You won a $500 gift card",
                   text: "Claim your prize before Friday.", isUnread: true),
        ]
        let trash = [single(Self.work.id, "thread-trash-1", from: MailAddress(name: "Weekly Swift", address: "hello@weekly.example"),
                            date: at(daysAgo: 12, hour: 7, minute: 0), subject: "Issue 411: Faster builds",
                            text: "This week: build times and the new linker.")]
        return [FixtureMailTransport(account: Self.work, threads: workThreads(), spam: spam, trash: trash,
                                     labels: [("L1", "거래처"), ("L2", "거래처/견적"), ("L3", "채용")]),
                FixtureMailTransport(account: Self.personal, threads: personalThreads(),
                                     labels: [("P1", "여행"), ("P2", "영수증")])]
    }

    func at(daysAgo: Int, hour: Int, minute: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: .now)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private func workThreads() -> [MailThread] {
        let account = Self.work.id
        let messages = [
            message("q1", from: Self.haneul, to: [Self.me], date: at(daysAgo: 6, hour: 10, minute: 5),
                    subject: "견적서 회신 부탁드립니다",
                    text: "안녕하세요, 김하늘입니다.\n\n지난 미팅에서 말씀드린 연간 유지보수 견적서를 보내 드립니다. 검토해 보시고 궁금한 점이 있으면 알려 주세요."),
            message("q2", from: Self.me, to: [Self.haneul], date: at(daysAgo: 5, hour: 16, minute: 40),
                    subject: "Re: 견적서 회신 부탁드립니다",
                    text: "보내 주셔서 감사합니다. 내부 검토 뒤에 다시 연락드리겠습니다."),
            message("q3", from: Self.haneul, to: [Self.me], cc: [MailAddress(name: "이도윤", address: "doyun@vendor.example")],
                    date: at(daysAgo: 0, hour: 14, minute: 14), subject: "Re: 견적서 회신 부탁드립니다",
                    text: "안녕하세요.\n\n지난주 말씀드린 견적서의 수정본을 첨부합니다. 유지보수 범위에 모니터링을 더했고, 연간 금액은 그대로입니다.\n\n금요일까지 회신 주시면 다음 달 1일부터 시작할 수 있도록 일정을 맞추겠습니다.\n\n감사합니다.\n김하늘 드림",
                    attachments: [MailAttachment(id: "a1", name: "견적서_v3.pdf", size: 186_400, mimeType: "application/pdf")],
                    isUnread: true),
            message("q4", from: Self.me, to: [Self.haneul], date: at(daysAgo: 0, hour: 14, minute: 20),
                    subject: "Re: 견적서 회신 부탁드립니다",
                    text: "김하늘 님, 수정본 잘 받았습니다. 모니터링 범위를 더해 주셔서 감사합니다.\n내부 검토를 거쳐 목요일까지 회신드리겠습니다.",
                    isDraft: true),
        ]
        return [
            thread(account, Self.quoteThread, messages, isUnread: true, hasDraft: true),
            single(account, "thread-ci", from: MailAddress(name: "GitHub", address: "notifications@github.example"),
                   date: at(daysAgo: 0, hour: 13, minute: 2), subject: "[acme/web] CI passed for #312",
                   text: "All checks have passed on the pull request \"Speed up the dashboard query\".", isUnread: true),
            single(account, "thread-invite", from: MailAddress(name: "Jordan Lee", address: "jordan@acme.example"),
                   date: at(daysAgo: 1, hour: 18, minute: 30), subject: "Design review moved to Thursday",
                   text: "Moving the design review to Thursday 3pm so Mina can join. Same room."),
            single(account, "thread-report", from: MailAddress(name: "박서준", address: "seojun@acme.example"),
                   date: at(daysAgo: 3, hour: 9, minute: 12), subject: "10월 운영 지표 정리",
                   text: "10월 운영 지표를 정리해 공유드립니다. 신규 가입이 지난달보다 12% 늘었습니다.",
                   attachments: [MailAttachment(id: "a2", name: "10월_지표.xlsx", size: 42_100, mimeType: "application/vnd.ms-excel")]),
        ]
    }

    private func personalThreads() -> [MailThread] {
        let account = Self.personal.id
        return [
            single(account, "thread-bank", from: MailAddress(name: "예시은행", address: "notice@bank.example"),
                   date: at(daysAgo: 0, hour: 9, minute: 40), subject: "11월 카드 이용 대금 안내",
                   text: "11월 결제 예정 금액을 안내해 드립니다. 자세한 내역은 앱에서 확인하세요.", isUnread: true),
            single(account, "thread-trip", from: MailAddress(name: "Air Example", address: "booking@air.example"),
                   date: at(daysAgo: 2, hour: 20, minute: 15), subject: "Your trip to Jeju is confirmed",
                   text: "Booking reference K7Q2LM. Check in opens 24 hours before departure."),
            single(account, "thread-news", from: MailAddress(name: "Weekly Swift", address: "hello@weekly.example"),
                   date: at(daysAgo: 9, hour: 7, minute: 0), subject: "Issue 412: Observation in practice",
                   text: "This week: making observation cheap in long lists, and what changed in the toolchain."),
        ]
    }

    func message(_ id: String, from: MailAddress, to: [MailAddress], cc: [MailAddress] = [], date: Date,
                         subject: String, text: String, attachments: [MailAttachment] = [],
                         isDraft: Bool = false, isUnread: Bool = false) -> MailMessage {
        MailMessage(id: id, from: from, to: to, cc: cc, date: date, subject: subject,
                    snippet: String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(90)),
                    text: text, html: nil, attachments: attachments, isDraft: isDraft, isUnread: isUnread)
    }

    func thread(_ account: UUID, _ id: String, _ messages: [MailMessage], isUnread: Bool = false,
                        hasDraft: Bool = false) -> MailThread {
        let sent = messages.filter { !$0.isDraft }
        let last = sent.last ?? messages[messages.count - 1]
        var senders: [MailAddress] = []
        for message in sent.reversed() where !senders.contains(message.from) { senders.append(message.from) }
        let summary = MailThreadSummary(
            id: MailThreadKey(accountID: account, threadID: id), subject: messages[0].subject, senders: senders,
            snippet: last.snippet, date: last.date, messageCount: sent.count, isUnread: isUnread, isStarred: false,
            hasAttachments: messages.contains { !$0.attachments.isEmpty }, hasDraft: hasDraft)
        return MailThread(summary: summary, messages: messages,
                          webURL: URL(string: "https://mail.example/thread/\(id)"))
    }

    func single(_ account: UUID, _ id: String, from: MailAddress, date: Date, subject: String, text: String,
                        attachments: [MailAttachment] = [], isUnread: Bool = false) -> MailThread {
        thread(account, id, [message(id + "-1", from: from, to: [Self.me], date: date, subject: subject, text: text,
                                     attachments: attachments, isUnread: isUnread)], isUnread: isUnread)
    }
}

actor FixtureMailTransport: MailAccountTransport {
    nonisolated let account: MailAccount
    private var threads: [String: MailThread]
    private var places: [String: String] = [:]
    private let labels: [(id: String, path: String)]
    private(set) var changes: [(String, MailThreadChange)] = []
    private var history = 0
    private var arrivals: [(step: Int, thread: String)] = []

    nonisolated let abilities: MailAbilities
    private var failing: Set<String> = []
    private var promoted: Set<String> = []
    private var renamesOnMove = false

    init(account: MailAccount, threads: [MailThread], spam: [MailThread] = [], trash: [MailThread] = [],
         labels: [(id: String, path: String)] = [], abilities: MailAbilities = .basic) {
        self.account = account
        self.abilities = abilities
        self.threads = Dictionary(uniqueKeysWithValues: (threads + spam + trash).map { ($0.summary.id.threadID, $0) })
        for thread in spam { places[thread.summary.id.threadID] = "SPAM" }
        for thread in trash { places[thread.summary.id.threadID] = "TRASH" }
        self.labels = labels
    }

    private var foldersReadsToFail = 0
    private var renamed: [String: String] = [:]
    private var failsPromotions = false
    private var isHolding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func renameFolder(_ folderID: String, to name: String) async throws { renamed[folderID] = name }
    func failPromotions(_ fails: Bool) { failsPromotions = fails }
    func holdChanges() { isHolding = true }
    func holdNoMoreChanges() { isHolding = false }
    func releaseChanges() {
        isHolding = false
        held.forEach { $0.resume() }
        held = []
    }

    private var isHoldingInbox = false
    private var heldInbox: CheckedContinuation<Void, Never>?
    var isInboxWaiting: Bool { heldInbox != nil }

    func holdInbox() { isHoldingInbox = true }
    func releaseInbox() {
        heldInbox?.resume()
        heldInbox = nil
    }

    func failNextFoldersRead(_ times: Int = 1) { foldersReadsToFail = times }

    func folders() async throws -> [MailFolder] {
        if foldersReadsToFail > 0 {
            foldersReadsToFail -= 1
            throw MailFailure(kind: .unavailable, message: "The folders could not be read just now")
        }
        let summaries = threads.values.map(\.summary)
        func unread(in place: String) -> Int {
            summaries.filter { (places[$0.id.threadID] ?? "INBOX") == place && $0.isUnread }.count
        }
        var folders = GmailMailTransport.systemFolders
        for index in folders.indices {
            switch folders[index].id {
            case "INBOX": folders[index].unreadCount = unread(in: "INBOX")
            case "SPAM": folders[index].unreadCount = unread(in: "SPAM")
            case "DRAFT": folders[index].unreadCount = summaries.filter(\.hasDraft).count
            default: break
            }
        }
        return folders + labels.map { label in
            let parts = label.path.split(separator: "/")
            return MailFolder(id: label.id, name: renamed[label.id] ?? String(parts.last ?? ""), role: .label, depth: parts.count - 1)
        }
    }

    var pageSize = 50

    func setPageSize(_ size: Int) { pageSize = size }

    private var failsNextInboxRead = false
    private(set) var inboxReads = 0

    func failNextInboxRead() { failsNextInboxRead = true }

    func inbox(pageToken: String?) async throws -> MailPage {
        inboxReads += 1
        if failsNextInboxRead {
            failsNextInboxRead = false
            throw MailFailure(kind: .unavailable, message: "The inbox could not be read just now")
        }
        return page(from: pageToken) { (places[$0.id.threadID] ?? "INBOX") == "INBOX" }
    }

    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        switch folder.role {
        case .inbox: try await inbox(pageToken: pageToken)
        case .spam, .trash: page { places[$0.id.threadID] == folder.id }
        case .starred: page(\.isStarred)
        case .drafts: page(\.hasDraft)
        case .archive: page { !["SPAM", "TRASH"].contains(places[$0.id.threadID] ?? "INBOX") }
        case .label: page { places[$0.id.threadID] == folder.id }
        case .sent: page { _ in false }
        }
    }

    private func page(from token: String? = nil, _ include: (MailThreadSummary) -> Bool) -> MailPage {
        let all = threads.values.map(\.summary).filter(include).sorted { $0.date > $1.date }.map(placed)
        let start = token.flatMap(Int.init) ?? 0
        let end = min(start + pageSize, all.count)
        return MailPage(threads: Array(all[start..<end]), nextPageToken: end < all.count ? String(end) : nil)
    }

    private func placed(_ summary: MailThreadSummary) -> MailThreadSummary {
        var summary = summary
        let place = places[summary.id.threadID] ?? "INBOX"
        summary.folderIDs = place == "ALL" ? [] : [place]
        return summary
    }

    func search(_ query: String, pageToken: String?) async throws -> MailPage {
        let words = query.lowercased().split(separator: " ")
        let found = threads.values.filter { thread in
            let text = ([thread.summary.subject] + thread.messages.map(\.text)).joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        return MailPage(threads: found.map(\.summary).sorted { $0.date > $1.date }.map(placed), nextPageToken: nil)
    }

    func find(_ query: MailSearchQuery, pageToken: String?) async throws -> MailPage {
        guard abilities.searchesByConditions, query.from ?? query.to != nil else {
            let page = try await search(query.plainWords, pageToken: pageToken)
            return MailPage(threads: page.threads.filter(query.admits), nextPageToken: page.nextPageToken)
        }
        return page { summary in
            !["SPAM", "TRASH"].contains(places[summary.id.threadID] ?? "INBOX") && (threads[summary.id.threadID]?.messages ?? []).contains { message in
                (query.from == nil || message.from.address == query.from)
                    && (query.to == nil || message.to.contains { $0.address == query.to })
            }
        }
    }

    func thread(_ threadID: String) async throws -> MailThread {
        guard let thread = threads[threadID] else { throw MailFailure(kind: .unavailable, message: "No such thread") }
        return thread
    }

    func deliver(_ thread: MailThread) {
        threads[thread.summary.id.threadID] = thread
        history += 1
        arrivals.append((history, thread.summary.id.threadID))
    }

    func changeCursor() async throws -> String { String(history) }

    private(set) var drafts: [String: MailComposition] = [:]
    private(set) var sent: [String] = []

    func saveDraft(_ composition: MailComposition) async throws -> String {
        let id = composition.draftID ?? "draft-\(drafts.count + 1)"
        drafts[id] = composition
        return id
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        drafts[draftID] = nil
        sent.append(draftID)
        return MailSentDraft(draftKept: false)
    }

    func discardDraft(_ draftID: String) async throws { drafts[draftID] = nil }

    func draftID(forMessage messageID: String) async throws -> String { "draft-of-\(messageID)" }

    func changes(since cursor: String) async throws -> MailChanges {
        let from = Int(cursor) ?? 0
        return MailChanges(cursor: String(history), changed: from != history,
                           arrivedThreadIDs: arrivals.filter { $0.step > from }.map(\.thread))
    }

    func fail(_ threadIDs: Set<String>) { failing = threadIDs }
    func renameOnMove() { renamesOnMove = true }
    func promote(_ threadIDs: Set<String>) { promoted = threadIDs }
    func place(of threadID: String) -> String { places[threadID] ?? "INBOX" }

    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        guard part != .all, abilities.supportsPromotionsSplit else {
            return part == .promotions ? MailPage(threads: [], nextPageToken: nil) : try await inbox(pageToken: pageToken)
        }
        if failsPromotions, part == .promotions { throw MailFailure(kind: .unavailable, message: "Promotions are out") }
        let page = try await inbox(pageToken: pageToken)
        if isHoldingInbox, part == .primary {
            isHoldingInbox = false
            await withCheckedContinuation { heldInbox = $0 }
        }
        return MailPage(threads: page.threads.filter { promoted.contains($0.id.threadID) == (part == .promotions) },
                        nextPageToken: page.nextPageToken)
    }

    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        changes.append((threadID, change))
        if failing.contains(threadID) { throw MailFailure(kind: .unavailable, message: "The server refused this one") }
        guard var thread = threads[threadID] else { return }
        switch change {
        case let .read(read): thread.summary.isUnread = !read
        case let .starred(starred): thread.summary.isStarred = starred
        case .archived: places[threadID] = "ALL"
        case .notSpam, .untrash: places[threadID] = nil
        case .trashed: places[threadID] = "TRASH"
        case .spam: places[threadID] = "SPAM"
        case let .moved(_, to): places[threadID] = to
        }
        threads[threadID] = thread
    }

    private func undo(of change: MailThreadChange) -> MailThreadChange? {
        guard change.needsMovingAbility || abilities.movesThreads else { return nil }
        return change == .archived ? .moved(from: "ALL", to: "INBOX") : change.needsMovingAbility ? change.plainUndo : nil
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        guard abilities.allows(change) else { return .failing(threadIDs, .unsupported) }
        if isHolding { await withCheckedContinuation { held.append($0) } }
        var result = MailChangeResult()
        for id in threadIDs where result.done[id] == nil && result.failed[id] == nil {
            let before = places[id]
            do {
                try await self.change(id, change)
            } catch {
                result.failed[id] = MailBatch.failure(error)
                continue
            }
            guard !change.movesThread || places[id] != before else {
                result.done[id] = MailChangeResult.Done(threadID: id, undo: nil, isUnchanged: true)
                continue
            }
            var now = id
            if renamesOnMove, case let .moved(_, to) = change, let thread = threads.removeValue(forKey: id) {
                now = "\(id.split(separator: "@").first ?? "")@\(to)"
                threads[now] = thread
                places[now] = places.removeValue(forKey: id)
            }
            result.done[id] = MailChangeResult.Done(threadID: now, undo: undo(of: change))
        }
        return result
    }
}
