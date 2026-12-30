import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient
import YardletRemote

@MainActor
final class SessionRailRenderingTests: XCTestCase {
    private typealias Fixtures = ComposerUnificationFixtures
    private static let folder = "session-rail-qa"

    private static func session(_ harness: HarnessKind, title: String = "Build the session rail") -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp/session-rail-qa/yardlet", directoryHint: .isDirectory),
                      runtimeExecutableURL: URL(filePath: "/tmp/\(harness.rawValue)"), title: title, status: .ready,
                      providerSessionID: "saved", providerOptions: ["permissionMode": "acceptEdits"])
    }

    private static let account = SessionRailAccount(name: "me@example.com", windows: [
        AccountLimitWindow(id: "5h", name: L10n.string("5 hour limit"), remainingPercent: 64,
                           resetsAt: Date().addingTimeInterval(2 * 3_600), evidence: .exactQuota),
        AccountLimitWindow(id: "7d", name: L10n.string("7 day limit"), remainingPercent: 81,
                           resetsAt: Date().addingTimeInterval(4 * 86_400), evidence: .exactQuota)
    ], checkedAt: Date().addingTimeInterval(-300))

    private static let connectors = ComposerConnectorList(rows: [
        .init(id: "n", name: "Notion", state: .needsAuthentication, toolCount: nil, source: .yardlet),
        .init(id: "l", name: "Linear", state: .connected, toolCount: 12, source: .yardlet),
        .init(id: "g", name: "github", state: .connected, toolCount: 40, source: .session),
        .init(id: "s", name: "Sentry", state: .connected, toolCount: 9, source: .session)
    ])

    private static let git = SessionRailGitInfo(branch: "feat/session-rail",
                                                branchURL: URL(string: "https://github.com/example/yardlet-macos/tree/feat/session-rail"),
                                                changes: GitChangeSummary(changedFiles: 7, additions: 412, deletions: 38,
                                                                          untrackedFiles: 2))

    private static func pullRequestState(_ json: String, logs: [String: PullRequestDetailCenter.TaskState.Log] = [:],
                                         problem: PullRequestCLIProblem? = nil) -> PullRequestDetailCenter.TaskState {
        var state = PullRequestDetailCenter.TaskState(url: PullRequestDetailTests.url, folder: URL(filePath: "/tmp"))
        state.detail = problem == nil ? GitHubPullRequestDetailParser.parse(Data(json.utf8)) : nil
        state.problem = problem
        state.mergeMethods = .all
        state.logs = logs
        return state
    }

    private static var failingState: PullRequestDetailCenter.TaskState {
        let json = PullRequestDetailTests.viewJSON(lintStatus: "COMPLETED", lintConclusion: "SUCCESS")
        let detail = GitHubPullRequestDetailParser.parse(Data(json.utf8))!
        return pullRequestState(json, logs: [detail.failedChecks[0].id: .loaded("""
            Run swift test --filter SessionRailTests
            Test Case 'SessionRailTests.testTheRailFits' started.
            SessionRailTests.swift:221: error: XCTAssertEqual failed: ("610") is not equal to ("611")
            Executed 16 tests, with 1 failure (0 unexpected) in 0.635 seconds
            Error: Process completed with exit code 1.
            """)])
    }

    private static let pullRequest = TaskPullRequest(number: 341, url: PullRequestDetailTests.url, repository: nil,
                                                     state: .open, checks: .failing, review: .changesRequested)

    private static func claudeContent(pullRequestState: PullRequestDetailCenter.TaskState? = nil,
                                      autoFix: PullRequestAutoFixRecord? = nil,
                                      others: [SessionRailContent.OtherPullRequest] = []) throws -> SessionRailContent {
        let entries = try SessionRailTests.claudeEntries()
        let options = ComposerSessionOptionsProjection.make(
            harness: .claudeCode, session: session(.claudeCode), providerCapabilities: Fixtures.claudeLiveCapabilities,
            providerUsage: Fixtures.providerUsage, entries: entries, isAttached: true)
        return SessionRailContent.make(
            session: session(.claudeCode), projectName: "yardlet",
            instructionSources: TaskInstructionSources(origin: .detected, paths: ["/tmp/session-rail-qa/yardlet/CLAUDE.md",
                                                                                  "/tmp/session-rail-qa/yardlet/AGENTS.md"]),
            git: git, options: options, connectors: connectors, account: account, entries: entries, codexPlan: nil,
            pullRequest: pullRequest, otherPullRequests: others, pullRequestState: pullRequestState ?? failingState,
            autoFix: autoFix)
    }

    private static func codexContent() -> SessionRailContent {
        let codex = session(.codex, title: "Migrate the session index")
        var capabilities = CodexCapabilityState()
        capabilities.modelCatalog = Fixtures.codexCatalog
        let options = ComposerSessionOptionsProjection.make(
            harness: .codex, session: codex, codexCapabilities: capabilities, providerCapabilities: nil,
            providerUsage: nil, codexTokenUsage: Fixtures.codexTokenUsage, isAttached: true)
        let plan = CodexPlanState(explanation: nil, steps: [
            CodexPlanStep(id: "1", text: "Read the current index schema", status: .completed),
            CodexPlanStep(id: "2", text: "Write the migration and its test", status: .inProgress),
            CodexPlanStep(id: "3", text: "Run the full suite", status: .pending)
        ])
        return SessionRailContent.make(
            session: codex, projectName: "yardlet", instructionSources: TaskInstructionSources(origin: .provider,
                                                                                               paths: ["/tmp/AGENTS.md"]),
            git: SessionRailGitInfo(branch: "main", branchURL: nil, changes: GitChangeSummary(changedFiles: 2, additions: 30, deletions: 4)),
            options: options, connectors: connectors, account: account, entries: [], codexPlan: plan, pullRequest: nil,
            pullRequestState: nil)
    }

    private static func openCodeContent() -> SessionRailContent {
        let openCode = session(.openCode, title: "Tidy the README")
        let options = ComposerSessionOptionsProjection.make(
            harness: .openCode, session: openCode, providerCapabilities: Fixtures.acpCapabilities, providerUsage: nil,
            isAttached: true)
        return SessionRailContent.make(
            session: openCode, projectName: "yardlet", instructionSources: TaskInstructionSources(origin: .detected, paths: []),
            git: SessionRailGitInfo(branch: "main", branchURL: nil, changes: nil), options: options, connectors: nil,
            account: nil, entries: [], codexPlan: nil, pullRequest: nil, pullRequestState: nil)
    }

    private static func preferences() -> SessionRailPreferenceStore {
        SessionRailPreferenceStore(defaults: UserDefaults(suiteName: testDefaultsSuite("SessionRailRenderingTests"))!)
    }

    private func rail(_ content: SessionRailContent, folds: SessionRailFolds,
                      actions: SessionRailActions = SessionRailActions(pullRequest: SessionRailPullRequestActions(),
                                                                      otherPullRequest: { _ in SessionRailPullRequestActions() }),
                      appearance: WindowlessRender.Appearance) -> some View {
        SessionRailView(content: content, folds: .constant(folds), preferences: Self.preferences(), actions: actions)
            .frame(height: 1500, alignment: .top)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
    }

    private var everyCardOpen: SessionRailFolds {
        var folds = SessionRailFolds()
        folds.setAll(folded: false)
        return folds
    }

    func testEveryCardOpenAndFoldedForEachHarness() throws {
        let directory = try WindowlessRender.directory(Self.folder)
        let claude = try Self.claudeContent()
        let width = SessionRailPlacement.width
        try WindowlessRender.hostedInBothAppearances("cards-claude-open", in: directory,
                                                     size: NSSize(width: width, height: 1500), passes: 12) { appearance in
            rail(claude, folds: everyCardOpen, appearance: appearance)
        }
        try WindowlessRender.hostedInBothAppearances("cards-claude-default", in: directory,
                                                     size: NSSize(width: width, height: 900), passes: 12) { appearance in
            rail(claude, folds: SessionRailFolds(), appearance: appearance)
        }
        var allFolded = SessionRailFolds()
        allFolded.setAll(folded: true)
        try WindowlessRender.hostedInBothAppearances("cards-claude-folded", in: directory,
                                                     size: NSSize(width: width, height: 420), passes: 8) { appearance in
            rail(claude, folds: allFolded, appearance: appearance)
        }
        try WindowlessRender.hostedInBothAppearances("cards-codex-open", in: directory,
                                                     size: NSSize(width: width, height: 1100), passes: 12) { appearance in
            rail(Self.codexContent(), folds: everyCardOpen, appearance: appearance)
        }
        try WindowlessRender.hostedInBothAppearances("cards-opencode-open", in: directory,
                                                     size: NSSize(width: width, height: 620), passes: 12) { appearance in
            rail(Self.openCodeContent(), folds: everyCardOpen, appearance: appearance)
        }

        var long = claude
        long.settings?.model?.menu.model?.currentValue = "default"
        let longName = "development.accounts@example-company.test (International Research and Engineering)"
        long.settings?.accountName = longName
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        var managed = false
        var cancelled = false
        let menu = SessionRailAccountMenu.local(session: Self.session(.claudeCode), store: store,
            runtimes: RuntimeSelectionStore(discoversRuntimes: false, loadsPersistedSelections: false),
            choose: { _ in XCTFail("No alternative account") }, manage: { managed = true })
        let empty = NSHostingMenu(rootView: SessionRailAccountMenuItems(menu: menu, currentName: longName)
            .environment(\.taskAccountMove, TaskAccountMoveNotice(accountName: "Pending", cancel: { cancelled = true })))
        empty.update()
        XCTAssertEqual(empty.item(withTitle: L10n.string("No other account can continue this task."))?.isEnabled, false)
        let cancel = try XCTUnwrap(empty.item(withTitle: L10n.string("Cancel account change")))
        empty.performActionForItem(at: empty.index(of: cancel))
        let manage = try XCTUnwrap(empty.item(withTitle: L10n.string("Manage accounts")))
        empty.performActionForItem(at: empty.index(of: manage))
        XCTAssertTrue(cancelled && managed)
        let actions = SessionRailActions(accountMenu: menu, pullRequest: SessionRailPullRequestActions())
        let column = SessionRailPlacement.width - 12 - 12 - 24
        for kind in long.cards(Self.preferences().preferences) {
            let body = SessionRailCardBody(kind: kind, content: long, actions: actions)
            let width = NSHostingController(rootView: body).sizeThatFits(in: CGSize(width: column, height: 2_000)).width
            XCTAssertLessThanOrEqual(width, column, kind.rawValue)
        }

        let language = Locale.preferredLanguages.first ?? "en"
        let size = NSSize(width: column, height: 140)
        for appearance in WindowlessRender.Appearance.allCases {
            let card = SessionRailCardBody(kind: .settings, content: long, actions: actions)
                .frame(width: column, height: size.height).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
            let host = WindowlessRender.Host(card, size: size, appearance: appearance)
            defer { host.close() }
            host.settle()
            try WindowlessRender.writePNG(try host.capture().bitmap, to:
                directory.appending(path: "settings-account-\(language)-\(appearance.suffix).png"))
            XCTAssertTrue(host.accessibilityElements().contains {
                $0.label == L10n.string("Account") && $0.value == longName && $0.role == "AXMenuButton"
            }, "\(host.accessibilityElements())")
        }

        let host = WindowlessRender.Host(rail(claude, folds: SessionRailFolds(), appearance: .light),
                                         size: NSSize(width: width, height: 900), appearance: .light)
        defer { host.close() }
        host.settle(passes: 8)
        let elements = host.accessibilityElements()
        XCTAssertTrue(elements.contains { $0.label == L10n.string("Session details") }, "\(elements)")
        let context = try XCTUnwrap(elements.first { $0.role == "AXButton" && $0.label == L10n.string("Context") })
        XCTAssertTrue(context.value.hasPrefix(L10n.string("Collapsed")), context.value)
        XCTAssertTrue(elements.contains { $0.role == "AXButton" && $0.label == L10n.string("Changes")
            && $0.value == L10n.string("Expanded") })
    }

    func testTheChangesCardInEachPullRequestState() throws {
        let directory = try WindowlessRender.directory(Self.folder)
        var on = PullRequestAutoFixRecord()
        on.choice = .on
        on.lastSentAt = Date().addingTimeInterval(-600)
        let states: [(String, PullRequestDetailCenter.TaskState, PullRequestAutoFixRecord?)] = [
            ("failing-log-question", Self.failingState, nil),
            ("running", Self.pullRequestState(PullRequestDetailTests.viewJSON()), PullRequestAutoFixRecord(choice: .off)),
            ("conflicts-auto-fix-on", Self.pullRequestState(PullRequestDetailTests.viewJSON(
                mergeState: "DIRTY", mergeable: "CONFLICTING", lintStatus: "COMPLETED", lintConclusion: "SUCCESS")), on),
            ("auto-merge-passing", Self.pullRequestState(PullRequestDetailTests.viewJSON(
                mergeState: "CLEAN", lintStatus: "COMPLETED", lintConclusion: "SUCCESS",
                autoMerge: #"{"mergeMethod":"SQUASH"}"#, testConclusion: "SUCCESS")), PullRequestAutoFixRecord(choice: .off)),
            ("awaiting-review", Self.pullRequestState(PullRequestDetailTests.viewJSON(
                lintStatus: "COMPLETED", lintConclusion: "SUCCESS", testConclusion: "SUCCESS")
                .replacingOccurrences(of: #"{"autoMergeRequest""#, with: """
                {"author":{"login":"author"},"comments":[{"author":{"login":"author"},"createdAt":"2026-10-17T08:00:00Z"}],
                 "reviews":[{"author":{"login":"reviewer"},"state":"CHANGES_REQUESTED","submittedAt":"2026-10-16T08:10:00Z"}],
                 "autoMergeRequest"
                """)), PullRequestAutoFixRecord(choice: .off)),
            ("merged-with-a-request", Self.pullRequestState(PullRequestDetailTests.viewJSON(
                state: "MERGED", lintStatus: "COMPLETED", lintConclusion: "SUCCESS", testConclusion: "SUCCESS")), nil),
            ("no-gh", Self.pullRequestState("", problem: .notInstalled), nil)
        ]
        for (name, state, autoFix) in states {
            let others: [SessionRailContent.OtherPullRequest] = name == "running" ? [
                .init(pullRequest: TaskPullRequest(number: 343, url: PullRequestDetailTests.url, repository: nil),
                      state: Self.pullRequestState(PullRequestDetailTests.viewJSON(
                        mergeState: "CLEAN", lintStatus: "COMPLETED", lintConclusion: "SUCCESS", testConclusion: "SUCCESS")
                        .replacingOccurrences(of: "341", with: "343")), autoFix: on),
                .init(pullRequest: TaskPullRequest(number: 342, url: URL(string: "https://github.com/o/r/pull/342")!,
                                                   repository: "o/r", state: .open, checks: .passing,
                                                   title: "Archive the conversations a finished session has left behind")),
                .init(pullRequest: TaskPullRequest(number: 330, url: URL(string: "https://github.com/o/r/pull/330")!,
                                                   repository: "o/r", state: .merged, title: "Read the unread list"))
            ] : []
            let content = try Self.claudeContent(pullRequestState: state, autoFix: autoFix, others: others)
            var folds = SessionRailFolds()
            folds.setAll(folded: true)
            folds.setFolded(.changes, false)
            try WindowlessRender.hostedInBothAppearances("changes-\(name)", in: directory,
                                                         size: NSSize(width: SessionRailPlacement.width, height: 1_100),
                                                         passes: 12) { appearance in
                rail(content, folds: folds, appearance: appearance)
            }
        }
        XCTAssertTrue(try Self.claudeContent(pullRequestState: Self.failingState).changes?.asksAboutAutoFix == true)
        XCTAssertFalse(try Self.claudeContent(pullRequestState: Self.failingState, autoFix: on).changes?.asksAboutAutoFix == true)
    }

    func testALongLimitNameMovesAboveItsMeterInsteadOfBeingCut() {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        func height(_ names: [String]) -> CGFloat {
            let limits = names.enumerated().map {
                SessionRailInfoUsage.Limit(id: "\($0.offset)", name: $0.element, remaining: UsageLimitRemaining(usedFraction: 0.4))
            }
            return NSHostingView(rootView: SessionRailInfoLimits(limits: limits).frame(width: DesignMetrics.info - 24)).fittingSize.height
        }
        let short = height(["5 hour limit", "7 day limit"])
        XCTAssertLessThanOrEqual(short, 54)
        XCTAssertGreaterThan(height(["Claude Opus 5.6 weekly all models limit", "7 day limit"]), short + 16)
    }

    func testTheNextDesignsRailCarriesItsToggleOnlyWhileInline() throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let claude = try Self.claudeContent()
        let task = UUID()
        var visibility = SessionRailVisibility()
        var shown = visibility.defaultShown
        visibility.setFits(true, for: task, shown: shown)
        for raises in [false, true] {
            if raises {
                visibility.setFits(false, for: task, shown: shown)
                visibility.toggle(for: task, shown: &shown)
            }
            XCTAssertEqual(visibility.isRaised(task, shown: shown), raises)
            let titleBar = WindowlessRender.Host(
                TaskSurfaceControls(showsSessionRail: visibility.isOnScreen(task, shown: shown), onToggleSessionRail: {},
                                    panelState: .constant(TaskSurfaceNavigationProjection.PanelState()),
                                    registersShortcuts: false,
                                    railCarriesItsToggle: visibility.isInline(task, shown: shown))
                    .frame(width: 400, height: ParityTheme.titleBarHeight),
                size: NSSize(width: 400, height: ParityTheme.titleBarHeight))
            let rail = WindowlessRender.Host(
                SessionRailInfoView(content: claude, preferences: Self.preferences(), actions: SessionRailActions(toggleInfo: {}),
                                    isRaised: visibility.isRaised(task, shown: shown))
                    .frame(height: 600, alignment: .top),
                size: NSSize(width: SessionRailPlacement.width, height: 600))
            defer { titleBar.close(); rail.close() }
            titleBar.settle(passes: 8)
            rail.settle(passes: 8)
            func toggles<Content: View>(_ host: WindowlessRender.Host<Content>) -> Int {
                host.accessibilityElements().filter { $0.label == L10n.string("Hide session rail") }.count
            }
            XCTAssertEqual(toggles(titleBar), raises ? 1 : 0, "title bar, raised: \(raises)")
            XCTAssertEqual(toggles(rail), raises ? 0 : 1, "rail, raised: \(raises)")
        }
    }

    func testRailCardsStayInsideTheViewportBesideALegacyScroller() throws {
        typealias Rail = SessionRailScrollView<EmptyView>
        XCTAssertEqual(Rail.trailingInset(scroller: 0), ParitySpace.s12)
        XCTAssertEqual(Rail.trailingInset(scroller: 6), 6)
        XCTAssertEqual(Rail.trailingInset(scroller: 15), ParitySpace.s4)
        XCTAssertEqual(Rail.trailingInset(scroller: 17), ParitySpace.s4)
        let directory = try WindowlessRender.directory(Self.folder)
        let claude = try Self.claudeContent()
        let agent = PersonalAgent(id: .init(accountID: "mac", userID: "local", agentID: "alpha", roomID: "alpha", provider: .hermes),
                                  name: "Alpha", rootThreadID: nil, isPaused: false, isPrimary: true)
        let details = PersonalAgentDetails()
        details.schedules = .loaded((0..<24).map {
            PersonalAgentSchedule(id: "s\($0)", title: "Post the weekly digest to the team channel \($0)", isEnabled: $0 % 3 != 0)
        })
        details.memory = .loaded([])
        for style in [NSScroller.Style.legacy, .overlay] {
            let restoreScrollers = WindowlessRender.scrollers(style)
            defer { restoreScrollers() }
            for appearance in WindowlessRender.Appearance.allCases {
                for (surface, raised) in [("rail", false), ("rail", true), ("details", false), ("details", true)] {
                    let size = NSSize(width: SessionRailPlacement.width, height: surface == "rail" ? 640 : 240)
                    let name = "\(surface)\(raised ? "-raised" : "")-\(style == .legacy ? "legacy" : "overlay")-\(appearance.suffix)"
                    let view: AnyView = surface == "rail"
                        ? AnyView(SessionRailView(content: claude, folds: .constant(everyCardOpen), preferences: Self.preferences(),
                                                  actions: SessionRailActions(pullRequest: SessionRailPullRequestActions()),
                                                  isRaised: raised))
                        : AnyView(PersonalAgentDetailsPanel(
                            agent: agent, avatar: nil, accountTitle: nil, details: details, isLoadingAttachment: false,
                            outputActions: PersonalAgentOutputActions(open: { _ in }, start: {}, readEarlier: {}, retry: {}),
                            retry: {}, loadMoreActivity: {}, close: raised ? {} : nil))
                    let host = WindowlessRender.Host(
                        view.frame(width: size.width, height: size.height)
                            .environment(\.colorScheme, appearance.colorScheme),
                        size: size, appearance: appearance)
                    defer { host.close() }
                    host.settle(scrollers: style)
                    let scroll = try XCTUnwrap(WindowlessRender.scrollViews(in: host.hosting).max {
                        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
                    }, name)
                    let viewport = scroll.contentView.bounds.width
                    let document = try XCTUnwrap(scroll.documentView?.frame, name)
                    XCTAssertEqual(scroll.scrollerStyle, style, name)
                    XCTAssertGreaterThan(document.height, size.height, name)
                    if style == .legacy { XCTAssertGreaterThan(scroll.bounds.width - viewport, 10, name) }
                    XCTAssertLessThanOrEqual(document.width, viewport + 0.5, "nothing runs past the viewport, \(name)")

                    let capture = try host.capture()
                    try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "legacy-scroller-\(name).png"))
                    let scroller = size.width - document.width
                    let edge = document.width - (scroller > 10 ? ParitySpace.s4 : ParitySpace.s12)
                    if style == .legacy { XCTAssertGreaterThan(scroller, 10, "the content takes the room beside the scroller, \(name)") }
                    let trailing = try XCTUnwrap(Self.trailingEdge(capture, before: viewport, rows: 40...(size.height - 40)), name)
                    XCTAssertLessThanOrEqual(trailing, edge + 0.5, "content keeps its trailing inset, \(name)")
                    if surface == "rail" {
                        XCTAssertEqual(trailing, edge, accuracy: 1, "cards' trailing edge, \(name)")
                    }
                }
            }
        }
    }

    private static func trailingEdge(_ capture: WindowlessRender.Capture, before end: CGFloat,
                                     rows: ClosedRange<CGFloat>) -> CGFloat? {
        let bitmap = capture.bitmap, scale = capture.backingScaleFactor
        guard let base = bitmap.colorAt(x: 2, y: Int(4 * scale))?.usingColorSpace(.deviceRGB) else { return nil }
        var right = Int.min
        for row in stride(from: rows.lowerBound, through: rows.upperBound, by: 2) {
            let y = Int(row * scale)
            for x in 0..<min(bitmap.pixelsWide, Int(end * scale)) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(color.redComponent - base.redComponent) + abs(color.greenComponent - base.greenComponent)
                    + abs(color.blueComponent - base.blueComponent) > 0.03 { right = max(right, x) }
            }
        }
        return right == Int.min ? nil : CGFloat(right + 1) / scale
    }

    func testTheRailBesideTheConversationWideNarrowWithAPanelAndRaised() throws {
        let directory = try WindowlessRender.directory(Self.folder)
        let cases: [(name: String, size: NSSize, panel: Bool, raised: Bool, shows: Bool, expanded: Bool)] = [
            ("task-wide", NSSize(width: 1240, height: 760), false, false, true, false),
            ("task-narrow-fits", NSSize(width: 700, height: 700), false, false, true, false),
            ("task-with-panel", NSSize(width: 1400, height: 760), true, false, true, false),
            ("task-panel-default-keeps-rail", NSSize(width: 1200, height: 700), true, false, true, false),
            ("task-panel-no-room", NSSize(width: 1000, height: 700), true, false, false, false),
            ("task-panel-floats", NSSize(width: 800, height: 700), true, false, false, false),
            ("task-panel-floats-760", NSSize(width: 760, height: 700), true, false, false, false),
            ("task-panel-sheet-620", NSSize(width: 620, height: 700), true, false, false, false),
            ("task-panel-sheet-expanded-620", NSSize(width: 620, height: 700), true, false, false, true),
            ("task-narrow-raised", NSSize(width: 600, height: 700), false, true, false, false)
        ]
        for item in cases {
            var captured: [Bool] = []
            for appearance in WindowlessRender.Appearance.allCases {
                let fixture = try TaskRailFixture(panel: item.panel, raised: item.raised)
                fixture.workspace.layout.isExpanded = item.expanded
                let host = WindowlessRender.Host(fixture.view
                    .frame(width: item.size.width, height: item.size.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme),
                    size: item.size, appearance: appearance)
                host.settle(passes: 30, interval: 0.04)
                try WindowlessRender.writePNG(host.capture().bitmap,
                                              to: directory.appending(path: "\(item.name)-\(appearance.suffix).png"))
                captured.append(fixture.window.isInline(fixture.session.id))
                if item.raised { XCTAssertTrue(fixture.window.isRaised(fixture.session.id)) }
                host.close()
            }
            XCTAssertEqual(captured, [item.shows, item.shows], item.name)
        }
    }
}

@MainActor
private struct TaskRailFixture {
    let session: SessionRecord
    let workspace = TaskWorkspaceState()
    let window = SessionRailWindowState()
    let entries: [TranscriptEntry]
    let details = PullRequestDetailCenter()
    let preferences = SessionRailPreferenceStore(defaults: UserDefaults(suiteName: testDefaultsSuite("TaskRailFixture"))!)

    init(panel: Bool, raised: Bool) throws {
        session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/session-rail-qa/yardlet", directoryHint: .isDirectory),
                                runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Build the session rail",
                                status: .ready, providerSessionID: "saved", providerOptions: ["permissionMode": "acceptEdits"])
        var builder = TranscriptBuilder()
        builder.appendUser("Show the details in a sidebar on the right, not a popover")
        entries = builder.entries + (try SessionRailTests.claudeEntries())
        if panel { workspace.setPanels(TaskSurfaceNavigationProjection.showing("files", in: workspace.panels)) }
        if raised { window.toggle(for: session.id) }
        details.setState({
            var state = PullRequestDetailCenter.TaskState(url: PullRequestDetailTests.url, folder: URL(filePath: "/tmp/session-rail-qa/yardlet", directoryHint: .isDirectory))
            state.detail = GitHubPullRequestDetailParser.parse(Data(PullRequestDetailTests.viewJSON(
                lintStatus: "COMPLETED", lintConclusion: "SUCCESS").utf8))
            return state
        }(), for: session.id)
    }

    var view: some View {
        FixtureHost(fixture: self)
    }

    struct FixtureHost: View {
        let fixture: TaskRailFixture
        @FocusState private var focused: TaskSurface?

        var body: some View {
            let workspace = fixture.workspace
            TaskDetail(
                session: fixture.session, composerDraft: TaskComposerDraft(), workspaceState: workspace,
                panelState: Binding(get: { workspace.panels }, set: { workspace.setPanels($0) }),
                focusedSurface: $focused, transcript: TaskTranscriptReader(fixture.entries), errorMessage: nil, codexTaskState: nil,
                codexHistorySelection: nil, codexQueue: [], codexCapabilities: .empty,
                providerCapabilities: ComposerUnificationFixtures.claudeLiveCapabilities,
                providerUsage: ComposerUnificationFixtures.providerUsage, isProviderAttached: true,
                onShowCodexCapabilities: {}, conversationActions: ConversationActions(showHarnessSettings: {}),
                composerActions: ComposerUnificationFixtures.claudeActions)
            .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
            .environment(\.sessionRail, SessionRailServices(
                window: fixture.window,
                preferences: fixture.preferences,
                projectName: "yardlet",
                account: { SessionRailAccount(name: "me@example.com", windows: [
                    AccountLimitWindow(id: "5h", name: L10n.string("5 hour limit"), remainingPercent: 64, resetsAt: nil,
                                       evidence: .exactQuota)]) },
                pullRequest: TaskPullRequest(number: 341, url: PullRequestDetailTests.url, repository: nil, state: .open,
                                             checks: .failing),
                details: fixture.details,
                readGit: nil,
                git: SessionRailGitInfo(branch: "feat/session-rail", branchURL: nil,
                                        changes: GitChangeSummary(changedFiles: 7, additions: 412, deletions: 38))))
        }
    }
}
