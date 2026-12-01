import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// Back and Forward in the window's top row (`TitleBarHistoryNavigation`): once, ahead of what heads the
/// window, for one task, for tabs and for a split view, and enabled as far as the window's history goes.
/// Review images go to `.build/title-bar-history-qa/`.
@MainActor
final class TitleBarHistoryRenderingTests: XCTestCase {
    private let now = Date()

    func testBackAndForwardLeadTheWindowsTopRowOnceForOneTaskTabsAndASplitView() async throws {
        let directory = try WindowlessRender.directory("title-bar-history-qa")
        let (model, sessions) = try makeModel()
        // Two tasks visited: Back goes to the first, Forward has nowhere to go.
        model.splits.activate(.session(sessions[0].id))
        model.splits.activate(.session(sessions[1].id))

        try await render("single", model: model, in: directory, size: NSSize(width: 1180, height: 640)) { host in
            try assertButtons(in: host, backEnabled: true, forwardEnabled: false)
        }
        try await render("single-sidebar-hidden", model: model, in: directory, size: NSSize(width: 1180, height: 640),
                         hidesSidebar: true) { _ in }
        // Narrow: the header part folds its buttons rather than run under Back and Forward.
        try await render("single-narrow", model: model, in: directory, size: NSSize(width: 760, height: 640)) { _ in }

        model.splits.openInOwnTab(sessions[2].id, before: nil)
        model.splits.openInOwnTab(sessions[3].id, before: nil)
        try await render("tabs", model: model, in: directory, size: NSSize(width: 1180, height: 640)) { host in
            try assertButtons(in: host, backEnabled: true, forwardEnabled: false)
        }

        let (splitModel, splitSessions) = try makeModel()
        splitModel.splits.activate(.session(splitSessions[2].id))
        splitModel.splits.activate(.session(splitSessions[0].id))
        splitModel.splits.split(.right, placing: splitSessions[1].id)
        try await render("split", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640)) { host in
            try assertButtons(in: host, backEnabled: true, forwardEnabled: false)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
            await host.settle(until: { splitModel.splits.selection == .session(splitSessions[2].id) })
            splitModel.splits.goForward()
        }
        try await render("split-sidebar-hidden", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640),
                         hidesSidebar: true) { _ in }
        if let split = splitModel.splits.activeSplit, let left = split.panes.first {
            splitModel.splits.focusPane(left.id)
        }
        try await render("split-left-focused", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640)) { _ in }
    }

    private func assertButtons(in host: WindowlessRender.Host<AnyView>, backEnabled: Bool, forwardEnabled: Bool,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let labels = host.accessibilityElements().map(\.label)
        XCTAssertEqual(labels.filter { $0 == L10n.string("Back") }.count, 1, "\(labels)", file: file, line: line)
        XCTAssertEqual(labels.filter { $0 == L10n.string("Forward") }.count, 1, "\(labels)", file: file, line: line)
        XCTAssertEqual(isEnabled(L10n.string("Back"), in: host.hosting), backEnabled, file: file, line: line)
        XCTAssertEqual(isEnabled(L10n.string("Forward"), in: host.hosting), forwardEnabled, file: file, line: line)
    }

    private func isEnabled(_ label: String, in root: NSView) -> Bool? {
        WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> Bool? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label { return child.isAccessibilityEnabled?() }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(root)
        }
    }

    /// The window drawn in both appearances, `check` run on the light one.
    private func render(_ name: String, model: AppModel, in directory: URL, size: NSSize, hidesSidebar: Bool = false,
                        check: (WindowlessRender.Host<AnyView>) async throws -> Void) async throws {
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(AnyView(MainWindow(model: model).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)), size: size, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 12)
            if hidesSidebar {
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Hide sidebar")))
                await host.settle(until: { !host.accessibilityElements().contains { $0.label == L10n.string("Hide sidebar") } })
                host.settle(passes: 6)
            }
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
            if appearance == .light { try await check(host) }
        }
    }

    private func makeModel() throws -> (AppModel, [SessionRecord]) {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-history-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "yardlet", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("TitleBarHistory-\(UUID().uuidString)")))
        let titles = ["Accept trailing commas in the parser", "Fix the sidebar search", "Release checklist",
                      "Title Codex threads by request"]
        let sessions = titles.enumerated().map { index, title in
            SessionRecord(harness: index.isMultiple(of: 2) ? .claudeCode : .codex, workspaceURL: folder,
                          runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title, titleOrigin: .provider,
                          status: .ready, updatedAt: now.addingTimeInterval(-Double(index) * 60))
        }
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults,
                                                                                         keyPrefix: "history."),
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil },
            sessionTitleRetryCount: 0,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        _ = model.projects.ensureProject(forRoot: folder)
        model.splits.restore(knownSessionIDs: Set(sessions.map(\.id)), fallbackSessionID: nil)
        return (model, sessions)
    }
}
