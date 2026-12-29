import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ClaudeProviderNoticeRenderingTests: XCTestCase {
    private static let moveWaits: [AccountMoveBlocker] = [
        .turn, .request, .messages, .shellCommand, .backgroundWork, .agents, .edit, .otherChange
    ]

    func testPlanLimitInTheComposer() throws {
        let directory = try WindowlessRender.directory("plan-limit-qa")
        let reading = HarnessAccountSnapshot(id: "work", harness: .claudeCode, providerID: nil, state: .signedIn,
            accountLabel: "engineering-team@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [AccountUsageMetric(id: "weekly", label: "Weekly", usedFraction: 1, detail: "",
                resetsAt: Date().addingTimeInterval(86400), evidence: .exactQuota)], canLogin: false, canLogout: false)
        let limit = try XCTUnwrap(PlanLimit(AccountChoice(harness: .claudeCode, connection: nil, snapshot: reading), model: nil))
        for appearance in [ColorScheme.light, .dark] {
            for width in [320, 660] {
                let draft = TaskComposerDraft()
                draft.text = width == 320 ? "보고서를 검토해 주세요." : "Review the project report."
                draft.blockedAction = .automatic
                var actions = ComposerActions()
                actions.planLimit = { _ in limit }
                actions.switchAccount = { {} }
                actions.sendOnce = { _, _ in }
                let view = PromptComposer(harness: .claudeCode, composerDraft: draft, isRunning: false, actions: actions)
                    .padding(12).frame(width: CGFloat(width)).background(ParityTheme.canvas)
                    .environment(\.locale, Locale(identifier: width == 320 ? "ko" : "en"))
                    .environment(\.colorScheme, appearance)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.frame.height, 120)
                let name = appearance == .dark ? "dark" : "light"
                try WindowlessRender.writePNG(WindowlessRender.capture(host), to: directory.appending(path: "\(name)-\(width).png"))
            }
        }
    }

    func testLimitCardsCompactionMarkersAndNoticeLinesRender() throws {
        let directory = try WindowlessRender.directory("claude-provider-notices-qa")
        let account = ProviderConnection(id: "work", name: "work@example.test", harness: .claudeCode, providerID: nil,
            homePath: "/tmp/claude-work", credentialSelector: nil)
        let session = HarnessRateLimit(status: .rejected, window: .session,
            resetsAt: Date().addingTimeInterval(2 * 3_600), usedFraction: 1,
            message: "You've hit your session limit · resets 3pm (Asia/Seoul)")
        let model = HarnessRateLimit(status: .rejected, window: .model, model: "Fable",
            resetsAt: Date().addingTimeInterval(3 * 86_400))
        let passed = [HarnessRateLimit(status: .rejected, window: .weekly, resetsAt: Date().addingTimeInterval(-3_600)),
                      HarnessRateLimit(status: .rejected, window: .model, model: "Opus",
                                       resetsAt: Date().addingTimeInterval(-2 * 3_600)),
                      HarnessRateLimit(status: .rejected, resetsAt: Date().addingTimeInterval(-1_800))]
        let latest = UUID(), armed = UUID()
        let store = ProviderConnectionStore()
        try store.save(account)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Limit", connection: nil)
        let accounts = UsageLimitAccounts(session: task, store: store,
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), others: [account])
        let notices = TaskProviderNotices(
            retry: HarnessProviderRetry(attempt: 3, maxRetries: 10, cause: .overloaded),
            limitWarning: HarnessRateLimit(status: .warning, window: .weekly,
                resetsAt: Date().addingTimeInterval(4 * 86_400), usedFraction: 0.91),
            autoContinueResetsAt: model.resetsAt,
            canContinue: true,
            accounts: { accounts },
            setAutoContinue: { _, _ in }
        )
        let resetsStore = ProviderConnectionStore()
        resetsStore.usesFixtureSnapshots = true
        resetsStore.publishDefaults([HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex",
            state: .signedIn, accountLabel: "codex@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [], usageResets: AccountUsageResets(availableCount: 2), canLogin: false, canLogout: true)])
        let resetContext = UsageResetContext(store: resetsStore,
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false))
        let codexNotices = TaskProviderNotices(canContinue: true, usageReset: {
            (resetsStore.choice(for: .codex, connection: nil), resetContext)
        })
        for appearance in [ColorScheme.light, .dark] {
            let view = VStack(alignment: .leading, spacing: 18) {
                UsageLimitCard(entryID: UUID(), limit: HarnessRateLimit(status: .rejected,
                    message: "You've hit your usage limit. Upgrade to Pro, or try again later."),
                    isLatest: true, notices: codexNotices)
                UsageLimitCard(entryID: latest, limit: session, isLatest: true, notices: notices)
                UsageLimitCard(entryID: armed, limit: model, isLatest: true, notices: notices)
                UsageLimitCard(entryID: UUID(), limit: HarnessRateLimit(status: .rejected,
                    message: "You've hit your limit · resets 3pm"), isLatest: false, notices: notices)
                ForEach(Array(passed.enumerated()), id: \.offset) { _, limit in
                    UsageLimitCard(entryID: UUID(), limit: limit, isLatest: false, notices: notices)
                }
                CompactionMarker(compaction: HarnessContextCompaction(phase: .started))
                CompactionMarker(compaction: HarnessContextCompaction(phase: .completed,
                    tokensBefore: 167_012, tokensAfter: 41_230))
                CompactionMarker(compaction: HarnessContextCompaction(phase: .failed,
                    message: "Conversation too long to summarize"))
                CompactionMarker(compaction: HarnessContextCompaction(phase: .started, whileIdle: true))
                CompactionMarker(compaction: HarnessContextCompaction(phase: .completed,
                    tokensBefore: 254_503, tokensAfter: 20_114, whileIdle: true))
                ProviderNoticeLines(notices: notices)
                ForEach(Array(Self.moveWaits.enumerated()), id: \.offset) { _, wait in
                    TaskAccountMoveLine(notice: TaskAccountMoveNotice(accountName: "work@example.test", waitsFor: wait,
                                                                      cancel: {}))
                }
            }
            .padding(20)
            .frame(width: 720)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.frame.height, 400)
            try WindowlessRender.writePNG(WindowlessRender.capture(host), to:
                directory.appending(path: appearance == .dark ? "notices-dark.png" : "notices-light.png"))
        }
    }

    func testAnAutomaticMoveWaitsForTheResetOrSaysWhereTheTaskGoes() throws {
        let directory = try WindowlessRender.directory("claude-provider-notices-qa")
        let soon = Date().addingTimeInterval(20 * 60)
        let store = ProviderConnectionStore()
        let next = ProviderConnection(id: "next", name: "next@example.test", harness: .claudeCode, providerID: nil,
            homePath: "/tmp/claude-next", credentialSelector: nil)
        try store.save(next)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Limit", connection: nil)
        let accounts = UsageLimitAccounts(session: task, store: store,
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), others: [next])
        let waiting = TaskProviderNotices(autoContinueResetsAt: soon, canContinue: true, accounts: { accounts },
                                          setAutoContinue: { _, _ in })
        let moving = TaskProviderNotices(canContinue: true, accounts: { accounts }, setAutoContinue: { _, _ in })
        for appearance in [ColorScheme.light, .dark] {
            let view = VStack(alignment: .leading, spacing: 18) {
                UsageLimitCard(entryID: UUID(), limit: HarnessRateLimit(status: .rejected, window: .session,
                    resetsAt: soon, usedFraction: 1,
                    message: "You've hit your session limit · resets 3:20pm (Asia/Seoul)"),
                    isLatest: true, notices: waiting)
                Divider()
                UsageLimitCard(entryID: UUID(), limit: HarnessRateLimit(status: .rejected, window: .session,
                    resetsAt: Date().addingTimeInterval(3 * 3_600), usedFraction: 1,
                    message: "You've hit your session limit · resets 6pm (Asia/Seoul)"),
                    isLatest: true, notices: moving)
                TaskAccountMoveLine(notice: TaskAccountMoveNotice(accountName: next.name, waitsFor: .backgroundWork,
                                                                  cancel: {}))
            }
            .padding(20)
            .frame(width: 720)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.frame.height, 200)
            try WindowlessRender.writePNG(WindowlessRender.capture(host), to:
                directory.appending(path: appearance == .dark ? "automatic-move-dark.png" : "automatic-move-light.png"))
        }
    }

    func testTheConversationOffersToContinueOnlyFromTheLatestLimit() throws {
        let directory = try WindowlessRender.directory("claude-provider-notices-qa")
        let earlier = TranscriptEntry(content: .usageLimit(HarnessRateLimit(
            status: .rejected, window: .session, resetsAt: Date().addingTimeInterval(-3_600),
            message: "You've hit your session limit · resets 1pm"
        )))
        let waiting = TranscriptEntry(content: .usageLimit(HarnessRateLimit(
            status: .rejected, window: .weekly, resetsAt: Date().addingTimeInterval(2 * 86_400)
        )))
        let reset = TranscriptEntry(content: .usageLimit(HarnessRateLimit(
            status: .rejected, window: .session, resetsAt: Date().addingTimeInterval(-600),
            message: "You've hit your session limit · resets 3pm"
        )))
        let notice = TranscriptEntry(content: .user(text: """
            <task-notification>
            <task-id>a56354ab8ecfc0f4e</task-id>
            <status>failed</status>
            <summary>Agent "Review the parser" failed: You've hit your session limit · resets 3pm</summary>
            </task-notification>
            """))
        func entries(endingWith latest: TranscriptEntry, then after: [TranscriptEntry] = []) -> [TranscriptEntry] {
            [
                TranscriptEntry(content: .user(text: "Summarize the open issues")),
                TranscriptEntry(content: .assistant(text: "Reading the tracker.", isStreaming: false)),
                earlier,
                TranscriptEntry(content: .user(text: "Continue")),
                TranscriptEntry(content: .compaction(HarnessContextCompaction(phase: .completed, tokensBefore: 167_012,
                                                                              tokensAfter: 41_230))),
                TranscriptEntry(content: .assistant(text: "There are three open issues.", isStreaming: false)),
                latest
            ] + after
        }
        var resumed: [UUID] = []
        guard case let .usageLimit(armed) = waiting.content else { return XCTFail("A limit card") }
        let notices = TaskProviderNotices(autoContinueResetsAt: armed.resetsAt, canContinue: true,
                                          setAutoContinue: { _, _ in }, continueAfterReset: { resumed.append($0) })
        func conversation(endingWith latest: TranscriptEntry, then after: [TranscriptEntry] = []) -> TaskConversationView {
            TaskConversationView(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/yardlet"),
                                 entries: entries(endingWith: latest, then: after), sessionStatus: .ready,
                                 actions: ConversationActions(providerNotices: notices))
        }
        let sizes = [NSSize(width: 1_280, height: 920), NSSize(width: 920, height: 920)]
        for (latest, after, name) in [(waiting, [], "conversation"), (reset, [], "conversation-reset"),
                                      (reset, [notice], "conversation-reset-notice")] {
            for appearance in WindowlessRender.Appearance.allCases {
                for size in sizes {
                    let drawing = try ConversationDrawing.draw(conversation(endingWith: latest, then: after),
                                                               size: size, appearance: appearance)
                    try WindowlessRender.writePNG(drawing.capture.bitmap, to: directory.appending(
                        path: "\(name)-\(Int(size.width))-\(appearance.suffix).png"))
                    let listed = drawing.elements.map(\.description).joined(separator: "\n")
                    let switches = drawing.elements.filter { $0.role == "AXCheckBox" }
                    let resumes = drawing.elements.filter { $0.role == "AXButton" && $0.label == L10n.string("Resume") }
                    let pastResets = [earlier, latest].compactMap { entry -> String? in
                        guard case let .usageLimit(limit) = entry.content, let resetsAt = limit.resetsAt,
                              resetsAt <= Date() else { return nil }
                        return L10n.format("Your session limit reset at %@.", ProviderNoticeText.resetTime(resetsAt))
                    }
                    XCTAssertEqual(pastResets.count, latest.id == waiting.id ? 1 : 2)
                    for words in pastResets {
                        XCTAssertTrue(drawing.elements.contains { $0.label == words || $0.value == words },
                                      "\(words)\n\(listed)")
                    }
                    if latest.id == waiting.id {
                        XCTAssertEqual(switches.count, 1, listed)
                        XCTAssertEqual(switches.first?.value, "1", "the latest card is the armed one")
                        XCTAssertEqual(switches.first?.label, L10n.string("Auto-continue when limits reset"), listed)
                        XCTAssertTrue(resumes.isEmpty, "Nothing resumes before the reset\n\(listed)")
                    } else {
                        XCTAssertTrue(switches.isEmpty, "A reset that passed has nothing to wait for\n\(listed)")
                        XCTAssertEqual(resumes.count, 1, "Only the latest card resumes\n\(listed)")
                    }
                    let images = drawing.elements.filter { $0.role == "AXImage" }.count
                    XCTAssertEqual(images, 2, listed)
                }
            }
        }

        for after in [[], [notice]] {
            let host = WindowlessRender.Host(conversation(endingWith: reset, then: after)
                .frame(width: sizes[0].width, height: sizes[0].height, alignment: .top), size: sizes[0], appearance: .light)
            defer { host.close() }
            host.settle()
            XCTAssertTrue(host.hosting.pressButton(labeled: L10n.string("Resume")))
        }
        XCTAssertEqual(resumed, [reset.id, reset.id])
    }
}
