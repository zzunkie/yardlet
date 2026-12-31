import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class HomeWorkspace {
    private let model: AppModel
    private let home: NewTaskPane
    private let log: QAEventLog
    private let window: TaskSurfacePane.Window
    private let makeConversation: @MainActor () -> TaskConversationPane
    private let slot = Border()
    private(set) lazy var sidePanel = TaskSidePanel(conversation: slot, workspaces: model.taskWorkspaces, log: log)
    private lazy var terminal = TaskTerminalPanel(above: sidePanel.view, workspaces: model.taskWorkspaces, log: log)
    private var beside: BesideConversation?
    private lazy var panelTask = makePanelTask()
    private var generation = 0
    private var isPaused = false

    init(model: AppModel, home: NewTaskPane, log: QAEventLog, window: TaskSurfacePane.Window,
         makeConversation: @escaping @MainActor () -> TaskConversationPane) {
        self.model = model
        self.home = home
        self.log = log
        self.window = window
        self.makeConversation = makeConversation
        home.takesWorkspace = { [weak self] in self?.isHoldingHome ?? false }
        sidePanel.terminal = terminal
        sidePanel.tasks = SidePanelTasks(model: model) { [weak self] in self?.panelTask }
        sidePanel.taskTitle = { _ in L10n.string("New task") }
        sidePanel.windowHandle = window.handle
        sidePanel.onCover = { [slot] in slot.padding = Thickness(left: 0, top: 0, right: $0, bottom: 0) }
        sidePanel.isInFront = window.isInFront
        terminal.isInFront = window.isInFront
        sidePanel.isOnScreen = false
        terminal.isOnScreen = false
        terminal.windowHandle = window.handle
        sidePanel.onLeave = { [weak self] in self?.home.focus() }
        terminal.onLeave = { [weak self] in self?.sidePanel.leaveKeyboard() }
        var replyLinks = ConversationLinks(
            openTask: { [weak self] link, place in
                if let self, let task = self.replyTask { self.openTask(link, in: place, from: task) }
            },
            openFile: { [weak self] url in self?.openReplyFile(url) },
            openInPanel: { [weak self] in self?.sidePanel.openPage($0) },
            openChanges: { [weak self] _ in
                if let self, let task = self.replyTask { self.window.openChanges(of: task, in: self.model.taskWorkspaces) }
            },
            startSuggestedTask: { [weak self] prompt in
                guard let self, let task = self.replyTask else { return }
                self.home.reply?.onClose()
                self.window.startSuggestedTask(prompt, task)
            },
            pages: EmbeddedPageActions(draft: { [weak self] in self?.home.reply?.add($0) }))
        window.offerResults(in: &replyLinks, of: model)
        home.reply?.links = replyLinks
        terminal.attachSelection = { [weak self] selection, title in
            guard let self else { return }
            TerminalSelectionText.attach(selection, from: title, to: self.model.composerDrafts.home)
            self.home.focus()
        }
    }

    var view: Grid { terminal.view }
    private var isHoldingHome: Bool { slot.child != nil }

    func show() {
        if slot.child == nil { slot.child = home.view }
        follow()
    }

    func rest() {
        generation += 1
        terminal.show(nil)
    }

    func release() {
        rest()
        slot.child = nil
    }

    func end() {
        rest()
        sidePanel.show(nil)
        beside?.conversation.end()
    }

    var isOnScreen = false {
        didSet {
            sidePanel.isOnScreen = isOnScreen
            terminal.isOnScreen = isOnScreen
        }
    }

    func takePages() {
        guard isOnScreen else { return }
        sidePanel.takePage()
        terminal.takeSize()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        terminal.isPaused = paused
        beside?.setPaused(paused)
    }

    private func follow() {
        generation += 1
        let current = generation
        let folder = withObservationTracking { model.composerDrafts.home.workspaceURL } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        } ?? FileManager.default.homeDirectoryForCurrentUser
        sidePanel.show(.local(id: TaskWorkspaceStore.draftID, workspace: folder, additionalRoots: []))
        terminal.show(.init(id: TaskWorkspaceStore.draftID, folder: folder, additionalFolders: []))
    }

    private func makePanelTask() -> SidePanelTaskPane {
        let beside = makeConversation()
        beside.timeline.links = ConversationLinks(
            openTask: { [weak self, weak beside] link, place in
                if let task = beside?.session { self?.openTask(link, in: place, from: task) }
            },
            openFile: { [weak self, weak beside] url in
                if let task = beside?.session { self?.openFile(url, of: task) }
            },
            openInPanel: { [weak self] in self?.sidePanel.openPage($0) },
            openChanges: { [weak self, weak beside] _ in
                if let self, let task = beside?.session { self.window.openChanges(of: task, in: self.model.taskWorkspaces) }
            },
            startSuggestedTask: { [weak self, weak beside] prompt in
                if let task = beside?.session { self?.window.startSuggestedTask(prompt, task) }
            },
            pages: EmbeddedPageActions(draft: { [weak beside] in beside?.composer.add($0) }))
        window.offerResults(in: &beside.timeline.links, of: model)
        beside.composer.onContinueElsewhere = { [weak self] in self?.sidePanel.openTask($0) }
        beside.setPaused(isPaused)
        let agents = TaskAgentDoors(model: model, conversations: beside.conversations, controls: TaskAgentControls(),
                                    root: { [weak self] in self?.view })
        let screen = BesideConversation(conversation: beside, agents: agents, log: log)
        self.beside = screen
        return SidePanelTaskPane(model: model, splits: window.splits, beside: screen,
                                 openTask: window.openTask)
    }

    private var replyTask: SessionRecord? {
        home.reply?.sessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func openTask(_ link: TaskLink, in place: TaskLinkPlace?, from session: SessionRecord) {
        Task {
            if case let .conversation(id) = link,
               await model.antigravitySubagents(of: session).contains(where: { UUID(uuidString: $0.conversationID) == id }) {
                return window.openTask(session.id)
            }
            guard let task = await model.task(linkedBy: link) else {
                log.write("task link: not found")
                return WindowsExternalApps.openMissingTask(link)
            }
            switch place {
            case .newTab: window.actions()?.openInNewTab?(task.id)
            case .splitView: window.actions()?.openInSplitView?(task.id)
            case .sidePanel: sidePanel.openTask(task.id)
            case nil: window.openTask(task.id)
            }
        }
    }

    private func openReplyFile(_ url: URL) {
        guard let task = replyTask else { return }
        if let folder = model.composerDrafts.home.workspaceURL, Project.isSamePath(folder, task.workspaceURL) {
            sidePanel.openFile(url)
        } else {
            openFile(url, of: task)
        }
    }

    private func openFile(_ url: URL, of task: SessionRecord) {
        let replied = home.reply?.sessionID
        WorkspaceFilePlace.find(url, in: task.workspaceURL) { [weak self] place in
            guard let self, !self.isPaused, self.home.reply?.sessionID == replied else { return }
            if case let .folder(folder) = place {
                WindowsFileExplorer.open(folder)
                return
            }
            self.window.openTask(task.id)
            LocalRefusals.shared.clear(.opening)
            if !self.model.taskWorkspaces.state(for: task.id).openFileTab(place, in: task.workspaceURL) {
                WindowsBeep.refuse(place, of: url)
            }
        }
    }
}
