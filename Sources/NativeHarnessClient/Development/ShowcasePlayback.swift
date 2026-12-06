#if DEBUG
import AppKit
import Foundation

@MainActor
final class ShowcasePlayback {
    static let loopNotification = Notification.Name("Yardlet.showcase.loopStarted")
    static let roundSeconds = 17.0
    private static let resetSeconds = 1.5

    private static var current: ShowcasePlayback?

    private let model: AppModel
    private let sessionID = ShowcaseFixture.darkModeTaskID
    private let claudeID = ShowcaseFixture.flakyCheckoutTaskID
    private let workspace: URL
    private let reducer = CodexTaskReducer()
    private var state = CodexTaskState.empty
    private var sequence: UInt64 = 1_000
    private var roundStart = ContinuousClock.now

    private var workspacePath: String { workspace.path(percentEncoded: false) }

    private init(model: AppModel) {
        self.model = model
        workspace = ShowcaseFixture.projects(root: ShowcaseFixture.root()).web
    }

    static func start(model: AppModel) {
        guard current == nil else { return }
        let playback = ShowcasePlayback(model: model)
        current = playback
        model.pullRequests.setPullRequest(nil, for: ShowcaseFixture.darkModeTaskID)
        model.pullRequestDetails.forget(ShowcaseFixture.darkModeTaskID)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            await playback.reset()
            try? await Task.sleep(for: .seconds(1.5))
            while true { await playback.playRound() }
        }
    }

    private func playRound() async {
        roundStart = .now
        DistributedNotificationCenter.default().postNotificationName(
            Self.loopNotification, object: nil, userInfo: ["seconds": Self.roundSeconds], deliverImmediately: true)
        let claude = Task { await finishClaudeTask(at: 13.4) }

        await wait(until: 0.9)
        let draft = model.composerDrafts.home
        let request = ShowcaseFixture.latestRequest
        for (index, _) in request.enumerated() where index.isMultiple(of: 2) || index == request.count - 1 {
            draft.text = String(request.prefix(index + 1))
            try? await Task.sleep(for: .milliseconds(36))
        }
        draft.text = request

        await wait(until: 3.3)
        let isChoosingAccount = { $0 == L10n.string("Choose account") }
        let opened = Self.press(where: isChoosingAccount)
        await wait(until: 3.5)
        if CommandLine.arguments.contains("--ui-fixture-ignore-pointer") {
            for window in NSApp.windows { window.ignoresMouseEvents = true }
        }
        await wait(until: 4.7)
        if !Self.press(where: { $0.hasPrefix("jpark@example.net") }) {
            model.connections.selection[.codex] = ShowcaseFixture.Accounts.codexPersonal.id
            if opened { Self.press(where: isChoosingAccount) }
        }

        let sent = 5.8
        await wait(until: sent)
        _ = try? await model.store.unarchiveSession(id: sessionID)
        try? await model.store.updateSession(id: sessionID, status: .running, completionState: SessionCompletionState.none,
                                             updatesRecency: true)
        focusEmptyPane()
        model.splits.activate(.session(sessionID))
        draft.text = ""
        notify("turn/started", ["turn": .object([
            "id": .string(ShowcaseFixture.latestTurnID), "status": .string("inProgress"),
            "startedAt": .integer(Int64(Date().addingTimeInterval(-4).timeIntervalSince1970)), "items": .array([])
        ])])
        complete(ShowcaseFixture.userMessage("user-dark-mode", request))
        notify("turn/plan/updated", ["plan": ShowcaseFixture.plan(done: 0)])

        let items = ShowcaseFixture.latestTurnItems(workspacePath: workspacePath, answer: ShowcaseFixture.newTaskAnswer)
        func item(_ id: String) -> JSONValue { items.first { $0["id"]?.stringValue == id }! }

        await stream(item("note-dark-mode-1"), from: sent + 0.4, over: 0.8)
        await run(item("cmd-dark-mode-1"), from: sent + 1.4, for: 0.3)
        await run(item("cmd-dark-mode-2"), from: sent + 1.85, for: 0.25)
        await run(item("cmd-dark-mode-3"), from: sent + 2.2, for: 0.25)
        notify("turn/plan/updated", ["plan": ShowcaseFixture.plan(done: 1)])
        await stream(item("note-dark-mode-2"), from: sent + 2.6, over: 1.2)

        await wait(until: sent + 4.0)
        started(ShowcaseFixture.fileChange("patch-dark-mode", workspacePath: workspacePath, status: "inProgress"))
        notify("turn/plan/updated", ["plan": ShowcaseFixture.plan(done: 2)])
        await wait(until: sent + 4.8)
        complete(item("patch-dark-mode"))
        notify("turn/diff/updated", ["diff": .string(ShowcaseFixture.latestTurnDiff)])
        notify("turn/plan/updated", ["plan": ShowcaseFixture.plan(done: 3)])

        await wait(until: sent + 5.1)
        let tests = item("cmd-dark-mode-4")
        started(running(tests))
        for line in ShowcaseFixture.testOutput.split(separator: "\n", omittingEmptySubsequences: false) {
            notify("item/commandExecution/outputDelta", ["itemId": .string("cmd-dark-mode-4"), "delta": .string(line + "\n")])
            try? await Task.sleep(for: .milliseconds(80))
        }
        complete(tests)
        await run(item("cmd-dark-mode-5"), from: sent + 6.3, for: 0.4)
        notify("turn/plan/updated", ["plan": ShowcaseFixture.plan(done: 4)])

        await stream(item("answer-dark-mode"), from: sent + 6.9, over: 2.4)
        await wait(until: sent + 9.5)
        notify("turn/completed", ["turn": .object([
            "id": .string(ShowcaseFixture.latestTurnID), "status": .string("completed"),
            "durationMs": .integer(Int64(ShowcaseFixture.latestTurnDurationMs))
        ])])
        await setStatus(.completed, of: sessionID)

        await claude.value
        await wait(until: Self.roundSeconds)
        await reset()
        await wait(until: Self.roundSeconds + Self.resetSeconds)
    }

    private func reset() async {
        model.showVisualFixtureTranscript(ShowcaseFixture.flakyCheckoutTranscript(worktree: claudeWorktree), for: claudeID)
        await setStatus(.running, of: claudeID)
        if model.store.sessions.contains(where: { $0.id == sessionID }) {
            model.splits.removeSession(sessionID)
            try? await model.store.archiveSession(id: sessionID)
        }
        state = ShowcaseFixture.newTaskState(workspacePath: workspacePath)
        sequence = 1_000
        model.showVisualFixtureCodexState(state, for: sessionID)
        model.splits.activate(.session(claudeID))
        if model.splits.activeSplit == nil { model.splits.split(.right) }
        focusEmptyPane()
        let draft = model.composerDrafts.home
        draft.text = ""
        draft.harness = .codex
        draft.workspaceURL = workspace
        draft.projectID = model.projects.project(containingRoot: workspace)?.id
        model.connections.selection[.codex] = nil
    }

    private func focusEmptyPane() {
        guard let pane = model.splits.activeSplit?.panes.first(where: { $0.sessionID == nil }) else { return }
        model.splits.focusPane(pane.id)
    }

    private var claudeWorktree: URL {
        model.store.sessions.first { $0.id == claudeID }?.workspaceURL ?? workspace
    }

    private func finishClaudeTask(at seconds: Double) async {
        await wait(until: seconds)
        model.showVisualFixtureTranscript(ShowcaseFixture.flakyCheckoutTranscript(worktree: claudeWorktree, finished: true),
                                          for: claudeID)
        await setStatus(.completed, of: claudeID)
    }

    private func wait(until seconds: Double) async {
        let deadline = roundStart + .milliseconds(Int(seconds * 1_000))
        if deadline > .now { try? await Task.sleep(until: deadline, clock: .continuous) }
    }

    private func notify(_ method: String, _ params: [String: JSONValue]) {
        sequence += 1
        var params = params
        params["threadId"] = .string(ShowcaseFixture.codexThreadID)
        if params["turnId"] == nil, !method.hasPrefix("turn/started"), !method.hasPrefix("turn/completed") {
            params["turnId"] = .string(ShowcaseFixture.latestTurnID)
        }
        _ = reducer.applyNotification(method: method, params: .object(params), sequence: sequence, to: &state)
        model.showVisualFixtureCodexState(state, for: sessionID)
    }

    private func started(_ item: JSONValue) { notify("item/started", ["item": item]) }
    private func complete(_ item: JSONValue) { notify("item/completed", ["item": item]) }

    private func running(_ item: JSONValue) -> JSONValue {
        guard case var .object(fields) = item else { return item }
        fields["status"] = .string("inProgress")
        fields["aggregatedOutput"] = .null
        fields["exitCode"] = nil
        fields["durationMs"] = nil
        return .object(fields)
    }

    private func run(_ item: JSONValue, from start: Double, for duration: Double) async {
        await wait(until: start)
        started(running(item))
        await wait(until: start + duration)
        complete(item)
    }

    private func stream(_ item: JSONValue, from start: Double, over duration: Double) async {
        guard let id = item["id"]?.stringValue, let text = item["text"]?.stringValue,
              case var .object(empty) = item else { return }
        await wait(until: start)
        empty["text"] = .string("")
        started(.object(empty))
        var pieces: [String] = []
        var piece = ""
        for character in text {
            piece.append(character)
            if character == " " || character == "\n" { pieces.append(piece); piece = "" }
        }
        if !piece.isEmpty { pieces.append(piece) }
        let chunk = max(1, pieces.count / max(1, Int(duration / 0.05)))
        for index in stride(from: 0, to: pieces.count, by: chunk) {
            notify("item/agentMessage/delta", ["itemId": .string(id),
                                               "delta": .string(pieces[index..<min(index + chunk, pieces.count)].joined())])
            await wait(until: start + duration * Double(index + chunk) / Double(pieces.count))
        }
        complete(item)
    }

    private func setStatus(_ status: SessionStatus, of id: UUID) async {
        try? await model.store.updateSession(id: id, status: status,
                                             completionState: status == .completed ? .completed : SessionCompletionState.none,
                                             updatesRecency: false)
    }

    @discardableResult
    private static func press(where matches: (String) -> Bool) -> Bool {
        withAccessibilityTree {
            func find(_ node: AnyObject) -> AnyObject? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if let label = child.accessibilityLabel?() ?? nil, matches(label) { return child }
                    if let found = find(child) { return found }
                }
                return nil
            }
            for window in NSApp.windows where window.isVisible {
                if let view = window.contentView, let element = find(view) {
                    return element.accessibilityPerformPress?() ?? false
                }
            }
            return false
        }
    }

    private static func withAccessibilityTree<T>(_ body: () -> T) -> T {
        let attribute = "AXEnhancedUserInterface" as NSString
        let app = NSApplication.shared
        let wasOn = (app.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: attribute)?
            .takeUnretainedValue() as? NSNumber)?.boolValue ?? false
        let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        _ = app.perform(set, with: NSNumber(value: true), with: attribute)
        defer { _ = app.perform(set, with: NSNumber(value: wasOn), with: attribute) }
        return body()
    }
}
#endif
