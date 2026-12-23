import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class RemoteHostDetail {
    let view = Grid()
    let model: RemoteHostModel
    var onUnpaired: () -> Void = {}
    var onUpdate: (Shown) -> Void = { _ in }
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let drafts: RemoteComposerDrafts
    private let body = Border()
    private let banner: RemoteConnectionBanner
    private let pane: RemoteTaskPane
    let panel: TaskSidePanel
    private let newTask: RemoteNewTaskPane
    private let placeholder = StackPanel()
    private let placeholderText = TextBlock()
    private let placeholderRefusal = TextBlock()
    private var placeholderNewTask = Button()
    private let unpaired = StackPanel()
    private var showing: Showing?
    private var isShown = false
    private var generation = 0
    private let followsModel: Bool
    private var ownSelection = RemoteHostModel.Selection.none
    private let viewer = UUID()
    private let mailWindowHandle: @MainActor () -> UInt64
    private var pendingProjectID: String?
    private var mail: MailPane?
    private var mailOver: RemoteHostModel.Selection?
    private let mailRefusal = Border()
    private enum Showing { case task, newTask, placeholder, unpaired, mail, mailRefusal }

    struct Shown {
        var selection: RemoteHostModel.Selection
        var session: SessionRecord?
        var connection: DesktopHostConnectionState
        var isMail = false
    }

    init(model: RemoteHostModel, directory: RemoteHostDirectory, drafts: RemoteComposerDrafts, log: QAEventLog,
         followsModel: Bool, windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.followsModel = followsModel
        self.directory = directory
        self.drafts = drafts
        self.log = log
        mailWindowHandle = { windowHandle() }
        banner = RemoteConnectionBanner(model: model, directory: directory, log: log)
        banner.onRemove = { [drafts] in drafts.stopSaving() }
        pane = RemoteTaskPane(model: model, drafts: drafts, log: log)
        panel = TaskSidePanel(conversation: pane.view, host: model, log: log)
        newTask = RemoteNewTaskPane(model: model, drafts: drafts, log: log)
        pane.windowHandle = windowHandle
        newTask.windowHandle = windowHandle
        newTask.onStarted = { [weak self] taskID in self?.choose(.task(taskID)) }
        newTask.onOpenTask = { [weak self] taskID in self?.choose(.task(taskID)) }
        pane.openTask = { [weak self] taskID in self?.choose(.task(taskID)) }
        pane.openDetail = { [weak self] in self?.panel.open($0) }
        panel.onLeave = { [weak self] in self?.pane.focus() }
        panel.makeDetail = { [model] detail, target, onClose in
            guard case let .remote(taskID) = target, case let .subtask(activityID, title) = detail else { return nil }
            return TaskDetailPanes.remoteSubtask(activityID, title: title, taskID: taskID, model: model, onClose: onClose)
        }
        for height in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(banner.view)
        try? Grid.setRow(body, 1)
        view.children.append(body)
        makePlaceholders()
    }

    var selection: RemoteHostModel.Selection {
        followsModel ? model.selection : ownSelection
    }

    private var selectedTaskID: String? {
        if case let .task(id) = selection { id } else { nil }
    }

    var shownSession: SessionRecord? {
        guard directory.host(model.id) != nil, let taskID = selectedTaskID, model.conversations[taskID] != nil
        else { return nil }
        let id = RemoteSidebarMirror.sessionID(for: taskID)
        return model.sidebar.sessions.first { $0.id == id }
    }

    func choose(_ selection: RemoteHostModel.Selection) {
        let leavesMail = mailOver != nil
        mailOver = nil
        if followsModel {
            model.select(selection)
            if leavesMail, isShown { follow() }
            return
        }
        guard selection != ownSelection else { return }
        ownSelection = selection
        model.commandError = nil
        guard isShown else { return }
        watchOwnTask()
        follow()
    }

    func showMail() {
        guard model.mailbox.isEnabled else { return }
        mailOver = selection
        if isShown { follow() }
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        banner.start()
        if !followsModel { watchOwnTask() }
        follow()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        banner.stop()
        if !followsModel { model.hideTasks(in: viewer) }
        leave()
        showing = nil
        body.child = nil
        pane.show(nil)
        panel.show(nil)
    }

    private func watchOwnTask() {
        if case let .task(taskID) = ownSelection { model.showTask(taskID, in: viewer) } else { model.hideTasks(in: viewer) }
    }

    func forget() {
        hide()
        panel.forgetAll()
        if !followsModel { ownSelection = .none }
    }

    func openFind() -> Bool {
        if showing == .mail { mail?.focusSearch() }
        return showing == .mail || showing == .task && pane.openFind()
    }

    func findNext(backward: Bool) -> Bool {
        showing == .task && pane.findNext(backward: backward)
    }

    func showNewTask(projectID: String?) {
        guard model.newTask != nil else { return }
        if showing == .newTask, selection == .newTask {
            newTask.hide()
            newTask.show(projectID: projectID)
        } else {
            pendingProjectID = projectID
            choose(.newTask)
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (taskID, isNewTask, isPaired, hasSnapshot, startsTasks, refusal, shown, readsMail) = withObservationTracking {
            let isMail = mailOver == selection && model.mailbox.isEnabled
            let taskID = selectedTaskID.flatMap { model.conversations[$0] == nil ? nil : $0 }
            return (taskID, selection == .newTask, directory.host(model.id) != nil, model.hasSnapshot,
                    model.newTask != nil, model.commandError,
                    Shown(selection: selection, session: isMail ? nil : shownSession,
                          connection: DesktopHostConnectionState(model.connection), isMail: isMail),
                    !model.needsMailCalendarPermission)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown, self.generation == current else { return }
                self.follow()
            }
        }
        onUpdate(shown)
        guard isPaired else {
            if showing != .unpaired {
                drafts.stopSaving()
                leave()
                showing = .unpaired
                body.child = unpaired
                pane.show(nil)
                panel.show(nil)
                log.write("remote unpaired: \(model.name)")
                onUnpaired()
            }
            return
        }
        if shown.isMail {
            pane.show(nil)
            panel.show(nil)
            showMail(allowed: readsMail)
            return
        }
        mailOver = nil
        if let taskID {
            if showing != .task {
                leave()
                showing = .task
                body.child = panel.view
            }
            pane.show(taskID)
            panel.show(.remote(taskID: taskID))
        } else if isNewTask {
            pane.show(nil)
            panel.show(nil)
            if showing != .newTask {
                leave()
                showing = .newTask
                body.child = newTask.view
                newTask.show(projectID: pendingProjectID)
                pendingProjectID = nil
            }
        } else {
            pane.show(nil)
            panel.show(nil)
            if showing != .placeholder {
                leave()
                showing = .placeholder
                body.child = placeholder
            }
            placeholderText.text = hasSnapshot ? L10n.format("Choose a task on %@, or start a new one.", model.name)
                : L10n.format("Connecting to %@…", model.name)
            placeholderNewTask.visibility = hasSnapshot && startsTasks ? .visible : .collapsed
            placeholderRefusal.text = refusal ?? ""
            placeholderRefusal.visibility = (refusal ?? "").isEmpty ? .collapsed : .visible
        }
    }

    private func leave() {
        if showing == .newTask { newTask.hide() }
        guard showing == .mail else { return }
        mail?.hide()
        model.mailbox.setVisible(false, window: viewer)
    }

    private func showMail(allowed: Bool) {
        guard showing != (allowed ? .mail : .mailRefusal) else { return }
        leave()
        guard allowed else {
            showing = .mailRefusal
            mailRefusal.child = MailParts.placeholder(
                glyph: "\u{E72E}", title: L10n.string("Mail"),
                detail: RemoteHostModel.message(for: RemoteError(.notAllowed, reason: .mailCalendar), host: model.name))
            body.child = mailRefusal
            return
        }
        showing = .mail
        let pane = mail ?? makeMail()
        mail = pane
        body.child = pane.view
        pane.show()
        model.mailbox.setVisible(true, window: viewer)
    }

    func leaveMail() {
        mail?.window.leave(model.mailbox)
    }

    private func makeMail() -> MailPane {
        let center = model.mailbox
        return MailPane(center: center, doors: .init(
            askAgent: { [weak self] thread in
                guard let self, let account = center.account(thread.summary.id.accountID) else { return }
                self.ask(MailText.handoff(thread, account: account, accounts: center.accounts))
            },
            openLink: { WindowsBrowser.openLink($0) }, windowHandle: mailWindowHandle), log: log)
    }

    private func ask(_ reference: String) {
        drafts.newTaskProjectID = RemoteTaskProjection.chatsProjectID
        let draft = drafts.newTask
        if !draft.text.contains(reference) {
            let kept = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.text = kept.isEmpty ? reference : kept + "\n\n" + reference
        }
        choose(.newTask)
    }

    private func makePlaceholders() {
        placeholder.spacing = 10
        placeholder.horizontalAlignment = .center
        placeholder.verticalAlignment = .center
        let mark = ConversationStyle.icon("\u{E7F4}", size: 22, brush: WindowsTheme.tertiaryText.brush)
        mark.horizontalAlignment = .center
        placeholder.children.append(mark)
        placeholderText.fontSize = ConversationStyle.calloutSize
        placeholderText.foreground = WindowsTheme.secondaryText.brush
        placeholderText.textAlignment = .center
        placeholder.children.append(placeholderText)
        placeholderNewTask = ConversationStyle.grayButton(L10n.string("New task")) { [weak self] in
            self?.choose(.newTask)
        }
        placeholderNewTask.fontSize = 12
        placeholderNewTask.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        placeholderNewTask.horizontalAlignment = .center
        placeholderNewTask.visibility = .collapsed
        placeholder.children.append(placeholderNewTask)
        placeholderRefusal.fontSize = 12
        placeholderRefusal.foreground = ComposerParts.orange.brush
        placeholderRefusal.textWrapping = .wrap
        placeholderRefusal.textAlignment = .center
        placeholderRefusal.maxWidth = 420
        placeholderRefusal.visibility = .collapsed
        placeholder.children.append(placeholderRefusal)

        unpaired.spacing = 8
        unpaired.horizontalAlignment = .center
        unpaired.verticalAlignment = .center
        let warning = ConversationStyle.icon(ConversationStyle.Glyph.warning, size: 22, brush: WindowsTheme.tertiaryText.brush)
        warning.horizontalAlignment = .center
        unpaired.children.append(warning)
        let title = ConversationStyle.text(L10n.string("This Mac is no longer paired."), size: ConversationStyle.calloutSize,
                                           semibold: true)
        title.textAlignment = .center
        unpaired.children.append(title)
        let hint = ConversationStyle.text(L10n.string("Pair it again from Settings › Connect to a Mac."),
                                          size: ConversationStyle.captionSize, tone: .secondary)
        hint.textAlignment = .center
        unpaired.children.append(hint)
    }
}
