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
    var openInNewTab: @MainActor (UUID) -> Void = { _ in }
    var openElsewhere: (@MainActor (RemoteHostModel.Selection, _ projectID: String?) -> Void)?
    var openHostWindow: (@MainActor () -> RemoteHostWindow?)?
    weak var column: SidebarColumn?
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let drafts: RemoteComposerDrafts
    private let body = Border()
    private let banner: RemoteConnectionBanner
    private let pane: RemoteTaskPane
    let panel: TaskSidePanel
    var drag: TaskDrag? {
        didSet {
            rail.drag = drag
            if let drag { panel.offerDrags(drag) }
        }
    }
    private let rail: RemoteHostRail
    var railFrame: RailFrame { rail.frame }
    var findDoor: ConversationFindDoor { pane.findDoor }
    private let terminal: TaskTerminalPanel
    private let newTask: RemoteNewTaskPane
    var computerPlace: NewTaskHostPlace { model.newTask == nil ? placeholderComputer : newTask.heroTitle.computer }
    private let placeholder = StackPanel()
    private let placeholderComputer = NewTaskHostPlace()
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
    private let presence: RemoteHostPresence
    private let sight: RemoteHostSight
    private let window: WindowActivity
    private let mailWindowHandle: @MainActor () -> UInt64
    private var pendingProjectID: String?
    private var mail: MailPane?
    private var calendar: CalendarPane?
    private var schedules: SchedulesPane?
    private var settings: RemoteHostSettingsPane?
    private var over: (place: Place, selection: RemoteHostModel.Selection, reveals: Int)? {
        didSet { if over == nil { startedBelow = nil } }
    }
    private(set) var startedBelow: String?
    private let refusal = Border()
    private let doors: Doors

    private final class Doors {
        var openLink: @MainActor (URL, String) -> Void = { _, _ in }
    }

    private var keyboard: KeyboardPromise?
    private var drawnTaskID: String?

    private enum Showing: Equatable { case task, newTask, placeholder, unpaired, place(Place), refused(Place, host: String) }

    enum Place: Equatable {
        case mail
        case calendar
        case schedules
        case settings

        var needsMailAndCalendar: Bool { self == .mail || self == .calendar }

        var title: String {
            switch self {
            case .mail: L10n.string("Mail")
            case .calendar: L10n.string("Calendar")
            case .schedules: L10n.string("Scheduled tasks")
            case .settings: L10n.string("Settings")
            }
        }
    }

    struct Shown {
        var selection: RemoteHostModel.Selection
        var session: SessionRecord?
        var hostName: String
        var connection: DesktopHostConnectionState
        var place: Place?
    }

    init(model: RemoteHostModel, directory: RemoteHostDirectory, drafts: RemoteComposerDrafts, log: QAEventLog,
         followsModel: Bool, harnessesHere: @escaping @MainActor () -> Set<HarnessKind>, window: WindowActivity,
         windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.window = window
        presence = RemoteHostPresence(window: window) { [model, viewer] state in
            model.setPresence(state.isPresent, front: state.isInFront, for: viewer, followsSelection: followsModel)
            log.write("remote presence: \(state.isPresent ? "here" : state.isInFront ? "idle" : "away")")
        }
        sight = RemoteHostSight(window: window, handle: { windowHandle() }) { [model, viewer] isSeen in
            model.setSight(isSeen, for: viewer, followsSelection: followsModel)
            log.write("remote window: \(isSeen ? "in sight" : "out of sight")")
        }
        model.onConversationFollowed = { taskID, isFollowed in
            log.write("remote conversation: \(isFollowed ? "taken again" : "let go") \(taskID.prefix(8))")
        }
        self.followsModel = followsModel
        self.directory = directory
        self.drafts = drafts
        self.log = log
        mailWindowHandle = { windowHandle() }
        banner = RemoteConnectionBanner(model: model, directory: directory, log: log)
        banner.onRemove = { [drafts] in drafts.stopSaving() }
        pane = RemoteTaskPane(model: model, drafts: drafts, harnessesHere: harnessesHere, log: log)
        rail = RemoteHostRail(conversation: pane.view, model: model, log: log)
        rail.frame.onLoseKeyboard = { [pane] in pane.holdKeyboard() }
        let panel = TaskSidePanel(conversation: rail.frame.view, host: model, log: log)
        self.panel = panel
        let doors = Doors()
        self.doors = doors
        terminal = TaskTerminalPanel(above: panel.view, places: .init(
            layout: { [weak panel] in $0.hostTaskID.flatMap { panel?.hostLayout($0) } },
            terminals: { [model] in
                $0.hostTaskID.map { id in model.terminals.workspace(for: id) { [weak doors] in doors?.openLink($0, id) } }
            }, note: { [model] in
                L10n.string(model.offersTerminalReattach
                    ? "Terminals keep running on the host when this window closes or the connection drops."
                    : "Closing this window or losing the connection ends its terminals.")
            }), log: log)
        terminal.isOffered = false
        newTask = RemoteNewTaskPane(model: model, drafts: drafts, log: log)
        pane.windowHandle = windowHandle
        pane.mayTakeKeyboard = { [weak self] in WindowKeyboard.holds(self?.keyboard) }
        newTask.windowHandle = windowHandle
        newTask.mayTakeKeyboard = { [weak self] in WindowKeyboard.holds(self?.keyboard) }
        newTask.onStarted = { [weak self] taskID in
            guard let self, self.isShown else { return }
            guard self.showing == .newTask else {
                if self.over != nil, self.selection == .newTask { self.startedBelow = taskID }
                return
            }
            self.go(to: .task(taskID))
        }
        newTask.onOpenSchedule = { [weak self] in self?.showSchedule($0) }
        newTask.onOpenEvent = { [weak self] in self?.showEvent($0) }
        newTask.onManageAccounts = { [weak self] in self?.showAccounts(of: $0) }
        newTask.onOpenUsage = { [weak self] in self?.openHostSettings(.usage) }
        newTask.onOpenTask = { [weak self] taskID in self?.go(to: .task(taskID)) }
        pane.openTask = { [weak self] taskID in self?.go(to: .task(taskID)) }
        pane.openStarted = { [weak self] started, from in
            guard let self, self.isShown, self.showing == .task, self.selectedTaskID == from else { return }
            self.go(to: .task(started))
        }
        pane.openDetail = { [weak self] in self?.panel.open($0) }
        pane.openLink = .init(task: { [weak self] in self?.open($0, in: $1) }, file: { [weak self] in self?.openFile($0) },
                              web: { [weak self] in self?.openWeb($0) },
                              changes: { [weak self] in self?.panel.openHostChanges($0) },
                              page: { [weak self] url in
            guard let self, let taskID = self.selectedTaskID else { return }
            self.model.openInHostBrowser(url, taskID: taskID)
        }, hostPage: { [weak self] in self?.openHostPage($0) })
        panel.onLeave = { [weak self] in self?.pane.focus() }
        connectRail()
        panel.terminal = terminal
        doors.openLink = { [weak self] url, _ in self?.openTerminalLink(url) }
        terminal.windowHandle = { windowHandle() }
        panel.windowHandle = { windowHandle() }
        terminal.onLeave = { [weak self] in self?.panel.leaveKeyboard() }
        terminal.attachSelection = { [weak self] selection, title in
            guard let self, let taskID = self.selectedTaskID else { return }
            TerminalSelectionText.attach(selection, from: title, to: self.drafts.draft(for: taskID))
            self.pane.focus()
        }
        panel.makeDetail = { [model, weak self] detail, target in
            guard case let .remote(taskID) = target, case let .subtask(activityID, _) = detail else { return nil }
            return TaskDetailPanes.remoteSubtask(activityID, taskID: taskID, model: model,
                                                 links: self?.pane.taskLinks ?? ConversationLinks())
        }
        for height in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(banner.view)
        KeyboardRest.prepare(body)
        banner.giveKeyboard = { [weak self] in self?.takeKeyboardFromBanner() }
        try? Grid.setRow(body, 1)
        view.children.append(body)
        makePlaceholders()
    }

    private func connectRail() {
        railFrame.isPanelOpen = { [weak self] in self?.panel.state.mode != nil }
        railFrame.onToggle = { [weak self] in self?.panel.fit() }
        panel.keepsRail = { [weak self] in self?.railFrame.isWanted ?? false }
        panel.onCover = { [weak self] in self?.pane.setCover($0) }
        rail.doors = .init(
            openWeb: { [weak self] in self?.openWeb($0) },
            openFile: { [weak self] in
                if RemoteFileReference.pagePath($0) == nil { self?.openFile($0) } else { self?.openHostPage($0) }
            },
            openChanges: { [weak self] in
                if let panel = self?.panel, panel.state.mode != .review { panel.toggle(.review) }
            },
            openTask: { [weak self] in self?.go(to: .task($0.uuidString)) },
            openDetail: { [weak self] in self?.panel.open($0) },
            manageAccounts: { [weak self] in self?.showAccounts(of: $0) },
            draftFix: { [drafts] text, taskID in
                let draft = drafts.draft(for: taskID)
                let isEmpty = draft.text.allSatisfy(\.isWhitespace)
                draft.text = isEmpty ? text : draft.text + "\n\n" + text
            },
            suggestions: { [weak self] in self?.pane.suggestions })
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

    var placeWords: String { "\(selection) \(over.map { "\($0.place)" } ?? "")" }

    var openSession: SessionRecord? { showing == .task ? shownSession : nil }

    var hostID: String { model.id }

    var tellsRefusals: Bool {
        guard isShown else { return false }
        return switch showing {
        case .task, .newTask, .placeholder, .place(.schedules), .place(.settings): true
        case .unpaired, .place(.mail), .place(.calendar), .refused, nil: false
        }
    }

    var openPanel: TaskSidePanel? { openSession == nil ? nil : panel }

    var openRail: RailFrame? { openSession == nil ? nil : rail.frame }

    private func promiseKeyboard() { keyboard = WindowKeyboard.promise(in: mailWindowHandle()) }

    func choose(_ selection: RemoteHostModel.Selection) {
        promiseKeyboard()
        let leavesPlace = over != nil
        over = nil
        if followsModel {
            model.select(selection)
            if leavesPlace || selection == .newTask, isShown { follow() }
            return
        }
        guard selection != ownSelection else {
            guard isShown else { return }
            if let taskID = selection.taskID, model.conversations[taskID] == nil {
                watchOwnTask()
                follow()
            } else if leavesPlace {
                follow()
            }
            return
        }
        model.dropRefusal(leaving: ownSelection.taskID)
        ownSelection = selection
        guard isShown else { return }
        watchOwnTask()
        follow()
    }

    func choose(session id: UUID) {
        choose(.task(model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString))
    }

    private func go(to next: RemoteHostModel.Selection, projectID: String? = nil) {
        if let openElsewhere, next != selection { return openElsewhere(next, projectID) }
        if let projectID { pendingProjectID = projectID }
        choose(next)
    }

    func returnToConversation() {
        if isShown { follow() }
        panel.returnToConversation()
        focus()
    }

    func followsBrowser() {
        if let taskID = selectedTaskID, model.taskInOwnWindow == nil { model.browser.follow(taskID) }
    }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { pane.emphasize(emphasis) }

    private func takeKeyboardFromBanner() {
        if showing == .task { pane.holdKeyboard() } else { KeyboardRest.take(in: body) }
    }

    func holdKeyboard() {
        if showing == .task { pane.holdKeyboard() }
    }

    func focus() {
        promiseKeyboard()
        if showing == .task { pane.focus() }
        if showing == .newTask { newTask.focus() }
    }

    func takeKeyboard() {
        focus()
        if showing != .task, showing != .newTask { KeyboardRest.take(in: body) }
    }

    func show(_ place: Place) {
        guard offers(place) else { return }
        over = (place, selection, model.reveals)
        if isShown { follow() }
        if showing == .place(.schedules), let schedules { column?.show(schedules.list) }
    }

    func leavePlace() {
        guard over != nil else { return }
        if let startedBelow { return go(to: .task(startedBelow)) }
        promiseKeyboard()
        over = nil
        if isShown { follow() }
    }

    private func offers(_ place: Place) -> Bool {
        switch place {
        case .mail: model.mailbox.isEnabled
        case .calendar: model.calendar.isEnabled
        case .schedules: model.offersSchedules
        case .settings: model.offersHostSettings
        }
    }

    func showSettings(_ section: SettingsSection? = nil) {
        guard offers(.settings) else { return }
        if let section { settingsPane.open(section) }
        show(.settings)
        if showing == .place(.settings) { settings?.focusSearch() }
    }

    private func openHostSettings(_ section: SettingsSection) {
        guard let openHostWindow else { return showSettings(section) }
        openHostWindow()?.showSettings(section)
    }

    func showAccounts(of harness: HarnessKind?) {
        guard offers(.settings) else { return }
        if let openHostWindow {
            openHostWindow()?.showAccounts(of: harness)
            return
        }
        settingsPane.openAccounts(of: harness)
        show(.settings)
    }

    private var settingsPane: RemoteHostSettingsPane {
        let pane = settings ?? RemoteHostSettingsPane(model: model, log: log, windowHandle: mailWindowHandle)
        settings = pane
        return pane
    }

    private func showSchedule(_ id: UUID) {
        guard offers(.schedules) else { return }
        (schedules ?? makeSchedules()).select(id)
        show(.schedules)
    }

    private func showEvent(_ event: CalendarEvent) {
        guard offers(.calendar) else { return }
        (calendar ?? makeCalendar()).window.reveal(event)
        show(.calendar)
    }

    func show() {
        guard !isShown else { return }
        if keyboard == nil { promiseKeyboard() }
        isShown = true
        banner.start()
        presence.show(true)
        sight.show(true)
        window.follow(viewer) { [weak self] in self?.restUnseen() }
        if !followsModel { watchOwnTask() }
        follow()
        restUnseen()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        banner.stop()
        presence.show(false)
        sight.show(false)
        window.unfollow(viewer)
        if !followsModel { model.hideTasks(in: viewer) }
        leave()
        pane.rest()
        showing = nil
        body.child = nil
        showPanels(of: nil)
    }

    private func restUnseen() {
        let isUnseen = !window.isInView
        pane.setPaused(isUnseen)
        newTask.isUnseen = isUnseen
        panel.isPaused = isUnseen
        railFrame.setPaused(isUnseen)
        terminal.isPaused = isUnseen
        schedules?.setPaused(isUnseen)
    }

    private func showPanels(of taskID: String?) {
        railFrame.show(taskID.map(RemoteSidebarMirror.sessionID))
        panel.show(taskID.map { .remote(taskID: $0) })
        terminal.show(taskID.map {
            .init(id: RemoteSidebarMirror.sessionID(for: $0), folder: RemoteTerminalModel.placeholderFolder(for: $0),
                  additionalFolders: [], hostTaskID: $0)
        })
    }

    private func openTerminalLink(_ url: URL) {
        LocalRefusals.shared.clear(.opening)
        switch ConversationLinkKind(url) {
        case let .task(link): open(link, in: TaskKeys.isControlDown ? .newTab : nil)
        case .web: openWeb(url)
        case .file: openFile(url)
        case .place, .other: WindowsBeep.refuse(L10n.format("%@ could not be opened.", url.absoluteString), about: .opening)
        }
    }

    private func open(_ link: TaskLink, in place: TaskLinkPlace?) {
        LocalRefusals.shared.clear(.opening)
        switch link {
        case let .task(id), let .conversation(id):
            guard model.task(id.uuidString) != nil else {
                return WindowsBeep.refuse(L10n.string("This task is no longer available."), about: .opening)
            }
            if place == .newTab { openInNewTab(id) } else { go(to: .task(id.uuidString)) }
        default: WindowsBeep.refuse()
        }
    }

    private func openFile(_ url: URL) {
        LocalRefusals.shared.clear(.opening)
        guard model.offersTaskFiles, let location = RemoteFileReference.location(url) else {
            return WindowsBeep.refuse(L10n.format("%@ could not be opened.", url.lastPathComponent), about: .opening)
        }
        panel.openHostFile(location)
    }

    private func openHostPage(_ url: URL) {
        guard let taskID = selectedTaskID, model.offersPages, let path = RemoteFileReference.pagePath(url) else { return openFile(url) }
        model.openHostPage(path, taskID: taskID)
    }

    private func openWeb(_ url: URL) {
        if let taskID = selectedTaskID, model.openHostBrowserLink(url, taskID: taskID) { return }
        WindowsBrowser.openLink(url)
    }

    private func watchOwnTask() {
        if case let .task(taskID) = ownSelection { model.showTask(taskID, in: viewer) } else { model.hideTasks(in: viewer) }
    }

    func forget() {
        hide()
        pane.show(nil)
        panel.forgetAll()
        if !followsModel { ownSelection = .none }
    }

    func openFind() -> Bool {
        if showing == .place(.mail) { mail?.focusSearch() }
        if showing == .place(.settings) { settings?.focusSearch() }
        let searches: [Showing] = [.place(.mail), .place(.settings)]
        return showing.map(searches.contains) == true || showing == .task && pane.openFind()
    }

    func findNext(backward: Bool) -> Bool {
        showing == .task && pane.findNext(backward: backward)
    }

    func showNewTask(projectID: String?) {
        if showing == .newTask, selection == .newTask {
            newTask.take(projectID: projectID)
        } else {
            pendingProjectID = projectID
            choose(.newTask)
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (taskID, isNewTask, isPaired, waiting, startsTasks, problem, shown, isAllowed, terminals) = withObservationTracking {
            let place = over.flatMap {
                $0.selection == selection && (!followsModel || $0.reveals == model.reveals) && offers($0.place) ? $0.place : nil
            }
            let taskID = selectedTaskID.flatMap { model.conversations[$0] == nil ? nil : $0 }
            return (taskID, selection == .newTask && model.newTask != nil, directory.host(model.id) != nil, taskID == nil ? waitingLine : "",
                    model.hasSnapshot && model.newTask != nil && selection != .newTask, model.refusal(for: nil),
                    Shown(selection: selection, session: place == nil ? shownSession : nil, hostName: model.name,
                          connection: model.listedConnection, place: place),
                    !model.needsMailCalendarPermission, model.offersTerminals)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown, self.generation == current else { return }
                self.follow()
            }
        }
        terminal.isOffered = terminals
        onUpdate(shown)
        model.setCovered(shown.place != nil, for: viewer)
        guard isPaired else {
            if showing != .unpaired {
                drafts.stopSaving()
                leave()
                showing = .unpaired
                body.child = unpaired
                pane.show(nil)
                showPanels(of: nil)
                log.write("remote unpaired: \(QAEventLog.masked(model.name))")
                onUnpaired()
            }
            return
        }
        if let place = shown.place {
            pane.show(nil)
            showPanels(of: nil)
            show(place, allowed: isAllowed || !place.needsMailAndCalendar, host: shown.hostName)
            return
        }
        over = nil
        if showing == .task, pane.isTyping {
            if taskID == nil, !isNewTask {
                promiseKeyboard()
            } else if taskID != drawnTaskID, !WindowKeyboard.holds(keyboard), WindowKeyboard.standing != .holds {
                pane.holdKeyboard()
            }
        }
        if showing == .newTask, taskID != nil, newTask.hasKeyboard { promiseKeyboard() }
        drawnTaskID = taskID
        if let taskID {
            if showing != .task {
                leave()
                showing = .task
                body.child = terminal.view
            }
            pane.show(taskID)
            showPanels(of: taskID)
        } else if isNewTask {
            pane.show(nil)
            showPanels(of: nil)
            if showing != .newTask {
                leave()
                showing = .newTask
                body.child = newTask.view
                newTask.show(projectID: pendingProjectID)
                pendingProjectID = nil
            }
        } else {
            pane.show(nil)
            showPanels(of: nil)
            if showing != .placeholder {
                leave()
                showing = .placeholder
                body.child = placeholder
            }
            placeholderText.text = waiting
            placeholderComputer.view.visibility = selection == .newTask ? .visible : .collapsed
            placeholderNewTask.visibility = startsTasks ? .visible : .collapsed
            WholeWords.show(problem ?? "", in: placeholderRefusal)
            placeholderRefusal.visibility = (problem ?? "").isEmpty ? .collapsed : .visible
        }
    }

    private var waitingLine: String {
        guard model.hasSnapshot else { return model.awayLine }
        if selection == .newTask { return model.noAgentLine }
        guard let selectedTaskID else { return model.nothingChosenLine }
        return model.isConnected && model.task(selectedTaskID) == nil
            ? L10n.format("This task is no longer on %@.", model.name) : model.awayLine
    }

    private func leave() {
        switch showing {
        case .newTask:
            newTask.hide()
        case .place(.mail):
            mail?.hide()
            model.mailbox.setVisible(false, window: viewer)
        case .place(.calendar):
            calendar?.hide()
        case .place(.schedules):
            schedules?.hide()
            if let schedules { column?.close(schedules.list) }
        case .place(.settings):
            settings?.hide()
        default:
            break
        }
    }

    private func show(_ place: Place, allowed: Bool, host: String) {
        let next: Showing = allowed ? .place(place) : .refused(place, host: host)
        guard showing != next else { return }
        leave()
        showing = next
        guard allowed else {
            refusal.child = MailParts.placeholder(
                glyph: "\u{E72E}", title: place.title,
                detail: RemoteHostModel.message(for: RemoteError(.notAllowed, reason: .mailCalendar), host: host))
            body.child = refusal
            return
        }
        switch place {
        case .mail:
            let pane = mail ?? makeMail()
            mail = pane
            body.child = pane.view
            pane.show()
            model.mailbox.setVisible(true, window: viewer)
        case .calendar:
            if model.offersSchedules { model.schedules.load() }
            let pane = calendar ?? makeCalendar()
            body.child = pane.view
            pane.show()
        case .schedules:
            model.schedules.load()
            let pane = schedules ?? makeSchedules()
            body.child = pane.view
            pane.show()
            column?.show(pane.list)
        case .settings:
            let pane = settingsPane
            body.child = pane.view
            pane.show()
        }
    }

    private func makeSchedules() -> SchedulesPane {
        let pane = SchedulesPane(source: .remote(model, log: log), log: log)
        pane.onOpenTask = { [weak self] id in
            guard let self else { return }
            let taskID = self.model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
            self.go(to: .task(taskID))
        }
        pane.list.onBack = { [weak self, weak pane] in
            if let pane { self?.column?.close(pane.list, returns: true) }
            self?.leavePlace()
        }
        pane.list.onReplaced = { [weak self] in
            if self?.over?.place == .schedules { self?.leavePlace() }
        }
        pane.setPaused(!window.isInView)
        schedules = pane
        return pane
    }

    private func makeCalendar() -> CalendarPane {
        let pane = CalendarPane(center: model.calendar, doors: .init(
            schedules: { [model] in model.schedules.definitions }, schedulesCalendar: { [model] in model.schedules.calendar },
            openSchedule: { [weak self] in self?.showSchedule($0) }, askAgent: { [weak self] in self?.ask($0) },
            openLink: { WindowsBrowser.openLink($0) }, openConnectors: connectorsDoor), log: log)
        calendar = pane
        return pane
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
            openLink: { WindowsBrowser.openLink($0) }, openConnectors: connectorsDoor, windowHandle: mailWindowHandle), log: log)
    }

    private var connectorsDoor: (@MainActor () -> Void)? {
        guard offers(.settings) else { return nil }
        return { [weak self] in self?.openHostSettings(.connectors) }
    }

    private func ask(_ reference: String) {
        let draft = drafts.newTask
        if !draft.text.contains(reference) {
            let kept = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.text = kept.isEmpty ? reference : kept + "\n\n" + reference
        }
        go(to: .newTask, projectID: RemoteTaskProjection.chatsProjectID)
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
        placeholder.children.append(placeholderComputer.view)
        placeholder.children.append(placeholderText)
        placeholderNewTask = ConversationStyle.grayButton(L10n.string("New task")) { [weak self] in
            self?.go(to: .newTask)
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
        let title = ConversationStyle.prose(L10n.string("This computer is no longer paired."), size: ConversationStyle.calloutSize,
                                            semibold: true)
        title.textAlignment = .center
        unpaired.children.append(title)
        let hint = ConversationStyle.prose(L10n.string("Pair it again from Settings › Connect to another computer."),
                                           size: ConversationStyle.captionSize, tone: .secondary)
        hint.textAlignment = .center
        unpaired.children.append(hint)
    }
}
