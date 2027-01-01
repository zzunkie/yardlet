import Foundation
import Observation
import UWP
import WinUI

struct SidebarListDoors {
    var isShown: @MainActor () -> Bool
    var restKeyboard: @MainActor () -> Void
}

@MainActor
final class WindowSidebarTabs {
    struct Doors {
        var choose: @MainActor (SidebarTab) -> Void
        var shownChanged: @MainActor () -> Void
        var linkChanged: @MainActor () -> Void
        var connect: @MainActor (String) -> Void
        var list: @MainActor (SidebarTab) -> FrameworkElement?
        var canWriteMail: @MainActor () -> Bool
        var newActionChanged: @MainActor (SidebarNewAction) -> Void
    }

    private struct Drawing: Equatable {
        var choices: SidebarTabChoices
        var linked: Set<SidebarTab>
        var newAction: SidebarNewAction
    }

    let row = SidebarTabRow()
    let keeper: SidebarTabKeeper
    private let model: AppModel
    private let sidebar: TaskSidebar
    private let doors: Doors
    private let tabs: SidebarTabsShown
    private var pages: [SidebarTab: ConnectServicePage] = [:]
    private var emptyLists: [SidebarTab: TextBlock] = [:]
    private var drawn: Drawing?
    private var reads = 0
    private var isEnded = false
    private(set) var current = SidebarTab.tasks
    private(set) var keepsKeyboard = false

    init(model: AppModel, sidebar: TaskSidebar, doors: Doors) {
        self.model = model
        self.sidebar = sidebar
        self.doors = doors
        tabs = SidebarTabsShown(in: model.preferences)
        keeper = SidebarTabKeeper(mailbox: model.mailbox, defaults: model.preferences)
        row.onChoose = { [weak self] tab, byKey in self?.choose(tab, keepsKeyboard: byKey) }
        row.onSet = { [weak self] in self?.set($0, isShown: $1) }
        row.isOn = { [weak self] in self?.tabs.tabs.contains($0) ?? true }
        row.onLeave = { [weak sidebar] in sidebar?.focusRow() }
        sidebar.onShowTasks = { [weak self] in self?.chooseSilently(.tasks) }
        sidebar.offerTabMenu(SidebarTabMenu.toggles(isOn: row.isOn, set: { [weak self] in self?.set($0, isShown: $1) }))
        follow()
    }

    func isLinked(_ tab: SidebarTab) -> Bool {
        tab == .tasks || tab == .notes || model.connectorCenter?.hasAccount(for: tab) == true
    }

    func isShown(_ tab: SidebarTab) -> Bool { tabs.tabs.contains(tab) }

    func page(for tab: SidebarTab) -> ConnectServicePage {
        if let page = pages[tab] { return page }
        let page = ConnectServicePage(tab) { [weak self] in self?.doors.connect($0) }
        pages[tab] = page
        return page
    }

    func show(_ tab: SidebarTab) {
        current = tab
        placeList()
        follow()
    }

    func choose(_ tab: SidebarTab, keepsKeyboard keeps: Bool = false) {
        keepsKeyboard = keeps
        doors.choose(tab)
        keepsKeyboard = false
        if keeps { row.focus() }
    }

    private func chooseSilently(_ tab: SidebarTab) {
        keepsKeyboard = true
        doors.choose(tab)
        keepsKeyboard = false
    }

    private func set(_ tab: SidebarTab, isShown: Bool) {
        if !isShown, tab == current { choose(.tasks, keepsKeyboard: row.hasKeyboard) }
        tabs.set(tab, isShown: isShown)
        follow()
    }

    func end() {
        isEnded = true
        reads += 1
        tabs.end()
        keeper.end()
    }

    private func placeList() {
        guard current != .tasks else { return sidebar.show(nil, as: .tasks) }
        guard isLinked(current), let list = doors.list(current) else { return sidebar.show(emptyList(current), as: .empty(current)) }
        sidebar.show(list, as: .list(current))
    }

    private func emptyList(_ tab: SidebarTab) -> TextBlock {
        if let list = emptyLists[tab] { return list }
        let list = ConnectServicePage.emptyList(for: tab)
        emptyLists[tab] = list
        return list
    }

    private func follow() {
        guard !isEnded else { return }
        reads += 1
        let read = reads
        let drawing = withObservationTracking { self.read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == read else { return }
                self.follow()
            }
        }
        draw(drawing)
    }

    private func read() -> Drawing {
        let shown = tabs.tabs, linked = Set(shown.filter(isLinked))
        let marked = SidebarTabChoices.marked(hasUnseenMail: model.mailbox.hasUnseenMail, current: current,
                                              tasksNeedAnswer: tasksNeedAnswer)
        return Drawing(choices: SidebarTabChoices(shown: shown, current: current, marked: marked), linked: linked,
                       newAction: SidebarNewAction.shown(in: current.section, canWriteMail: linked.contains(.mail)
                                                             && !model.mailbox.accounts.isEmpty && doors.canWriteMail()))
    }

    private var tasksNeedAnswer: Bool {
        let details = model.taskAttentionDetails
        return model.store.sessions.contains { SidebarRowMarkProjection.mark(of: $0, detail: details[$0.id]) == .needsAnswer }
    }

    private func draw(_ drawing: Drawing) {
        guard drawing != drawn else { return }
        let before = drawn
        drawn = drawing
        row.show(drawing.choices)
        if drawing.newAction != before?.newAction { doors.newActionChanged(drawing.newAction) }
        guard let before else { return }
        if before.choices.items.map(\.tab) != drawing.choices.items.map(\.tab) { doors.shownChanged() }
        if current != .tasks, before.linked.contains(current) != drawing.linked.contains(current) {
            doors.linkChanged()
            placeList()
        }
    }
}
