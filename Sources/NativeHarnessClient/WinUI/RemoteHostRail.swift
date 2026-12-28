import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteHostRail {
    struct Doors {
        var openWeb: @MainActor (URL) -> Void = { _ in }
        var openChanges: (@MainActor () -> Void)?
        var openTask: @MainActor (UUID) -> Void = { _ in }
        var openDetail: @MainActor (TaskSideDetail) -> Void = { _ in }
        var manageAccounts: (@MainActor (HarnessKind) -> Void)?
        var draftFix: @MainActor (_ text: String, _ taskID: String) -> Void = { _, _ in }
        var suggestions: @MainActor () -> TaskSuggestionActions? = { nil }
    }

    private(set) lazy var frame = RailFrame(conversation: conversation, pane: pane, feed: feed, workspaces: workspaces, log: log)
    var doors = Doors()
    private let conversation: UIElement
    private let model: RemoteHostModel
    private let log: QAEventLog
    private let preferences = SessionRailPreferenceStore()
    private let workspaces = TaskWorkspaceStore()
    private let chips = ComposerOptionChips()
    private lazy var feed = RemoteRailFeed(model: model, preferences: preferences)
    var drag: TaskDrag? {
        didSet { pane.drag = drag }
    }
    private lazy var pane = RailPane(preferences: preferences, workspaces: workspaces, log: log) { [weak self, chips] reading in
        self?.actions(reading) ?? RailActions(chips: chips)
    }

    init(conversation: UIElement, model: RemoteHostModel, log: QAEventLog) {
        self.conversation = conversation
        self.model = model
        self.log = log
        feed.suggestions = { [weak self] in self?.doors.suggestions() }
        feed.onRead = { [weak self] in self?.pane.show($0) }
        chips.host = { [weak self] in self?.frame.view }
        chips.redraw = { [weak self] in
            self?.feed.read()
            self?.pane.redraw(.settings)
        }
        chips.choose = { [weak self] id, value, apply in
            guard let self, let taskID = self.feed.taskID, let choice = apply.choice(id: id, value: value) else { return }
            self.log.write("remote rail \(id): \(value)")
            self.model.chooseTaskSetting(taskID, choice)
        }
        chips.prepareModels = { [weak self] hasChoices in
            guard let self, let taskID = self.feed.taskID else { return }
            await self.model.readTaskSettings(taskID, prepare: !hasChoices, modelsOnly: true)
        }
        chips.prepare = { [weak self] in
            guard let self, let taskID = self.feed.taskID else { return }
            await self.model.readTaskSettings(taskID, prepare: true)
        }
    }

    private func actions(_ reading: RailFeed.Reading) -> RailActions {
        let model = model
        var actions = RailActions(chips: chips)
        guard let taskID = feed.taskID else { return actions }
        actions.isOnHost = true
        actions.openURL = doors.openWeb
        actions.openFile = { [weak self] in self?.openCopy(of: $0, taskID: taskID, reveals: false) }
        actions.reveal = { [weak self] in self?.openCopy(of: $0, taskID: taskID, reveals: true) }
        actions.openChanges = model.offersReview ? doors.openChanges : nil
        actions.chooseOption = { [chips] id, value, apply in chips.choose(id, value, apply) }
        actions.compact = model.compactOffer(taskID).map { offer in
            .init(title: L10n.string("Compact session"), isAvailable: offer.isAvailable, reason: offer.unavailableReason) {
                model.compact(taskID)
            }
        }
        actions.setConnector = { id, isOn in
            Task { _ = await model.actOnComposer(taskID, action: "connector", itemID: id.uuidString, value: isOn ? "on" : "off") }
        }
        actions.suggestions = doors.suggestions()
        actions.openTask = doors.openTask
        actions.openHostBrowser = { model.showRailBrowser(taskID) }
        if model.offersSubtasks { actions.openDetail = doors.openDetail }
        actions.pullRequest = pullRequestActions(taskID)
        guard reading.isAttached else { return actions }
        actions.stopAgent = { model.stopRailAgent($0, in: taskID) }
        actions.stopTask = { model.performRailAction(taskID, action: "stopBackground", targetID: $0.id) }
        actions.stopTerminal = { model.performRailAction(taskID, action: "stopTerminal", targetID: $0.processID) }
        let running = (reading.content.backgroundTasks?.rows ?? []).filter(\.canStop).map(\.activity.id)
        let hasTerminals = !reading.content.backgroundTerminals.isEmpty
        actions.stopEverything = { [weak self] in
            self?.ask(L10n.string("Stop all running tasks?"), confirm: L10n.string("Stop all"), cancel: L10n.string("Keep running")) {
                for id in running { model.performRailAction(taskID, action: "stopBackground", targetID: id) }
                if hasTerminals { model.performRailAction(taskID, action: "stopAllTerminals", confirmed: true) }
            }
        }
        let source = TaskSource.remote(model)
        if source.managesTasks, TaskAccountSwitch.supports(reading.session.harness) {
            actions.chooseAccount = { [weak self, session = reading.session] in
                guard let self else { return }
                TaskAccountDialog(source: source, task: session, log: self.log, manage: self.doors.manageAccounts)
                    .show(in: self.frame.view)
            }
        }
        return actions
    }

    private func pullRequestActions(_ taskID: String) -> RailPullRequestActions {
        let model = model
        return RailPullRequestActions(
            refresh: { model.performRailAction(taskID, action: "refreshPR") },
            loadLog: { model.performRailAction(taskID, action: "loadLog", targetID: $0.id) },
            closeLog: { model.performRailAction(taskID, action: "closeLog", targetID: $0.id) },
            rerunFailed: { _ in model.performRailAction(taskID, action: "rerunFailed") },
            requestMerge: { [weak self] in self?.confirmMerge($0, in: taskID) },
            setAutoFix: { [weak self] isOn in
                let turn: @MainActor () -> Void = {
                    model.performRailAction(taskID, action: "setAutoFix", targetID: isOn ? "true" : "false", confirmed: true)
                }
                guard isOn else { return turn() }
                self?.ask(L10n.string("Turn on auto-fix"), detail: L10n.string("Fix CI"), confirm: L10n.string("Turn on auto-fix"),
                          then: turn)
            },
            draftFix: { [weak self] _ in
                self?.ask(L10n.string("Fix CI"),
                          detail: L10n.string("Put a request to fix the failing checks in the composer"),
                          confirm: L10n.string("Fix CI")) {
                    Task { [weak self] in
                        let response = await model.response(to: .railAction(taskID: taskID, action: "draftFix", targetID: nil,
                                                                            confirmed: true))
                        if response.ok, let text = response.output {
                            self?.doors.draftFix(text, taskID)
                        } else if !response.ok {
                            model.commandError = RemoteHostModel.message(for: response.error, host: model.name)
                        }
                    }
                }
            })
    }

    private func confirmMerge(_ kind: PullRequestMergeRequest.Kind, in taskID: String) {
        let model = model
        guard let detail = model.taskRailFacts[taskID]?.pullRequestDetail else { return }
        let merge = RemoteRailProjection.mergeKey(kind), asked = merge + "|" + (detail.headSHA ?? "")
        let request = Task { await model.perform(.railAction(taskID: taskID, action: "requestMerge", targetID: merge)) }
        let question = RailPullRequest.question(kind, number: detail.number)
        let answer: @MainActor (String, String?) -> Void = { action, target in
            Task {
                guard await request.value else { return }
                model.performRailAction(taskID, action: action, targetID: target, confirmed: target != nil)
            }
        }
        ask(question.title, confirm: question.confirm, otherwise: { answer("cancelMerge", nil) }, then: { answer("confirmMerge", asked) })
    }

    private func openCopy(of url: URL, taskID: String, reveals: Bool) {
        guard let path = RemoteFileReference.location(url)?.relativePath else { return WindowsBeep.refuse() }
        Task { [model] in
            switch await model.files.copy(taskID: taskID, path: path) {
            case let .success(copy):
                guard !reveals else { return WindowsFileExplorer.reveal(copy) }
                WindowsFileExplorer.openOrReveal(copy) {
                    model.commandError = L10n.format("%@ could not be opened in its app.", copy.lastPathComponent)
                }
            case let .failure(failure):
                model.commandError = failure.message(host: model.name)
            }
        }
    }

    private func ask(_ title: String, detail: String? = nil, confirm: String, cancel: String = L10n.string("Cancel"),
                     otherwise: @escaping @MainActor () -> Void = {}, then: @escaping @MainActor () -> Void) {
        let dialog = ContentDialog()
        dialog.title = title
        if let detail { dialog.content = ConversationStyle.text(detail, size: ConversationStyle.bodySize) }
        dialog.primaryButtonText = confirm
        dialog.closeButtonText = cancel
        dialog.defaultButton = .close
        dialog.place(over: frame.view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return otherwise() }
            then()
        }
    }
}
