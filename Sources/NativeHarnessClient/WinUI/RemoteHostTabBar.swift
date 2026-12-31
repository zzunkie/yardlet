import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class RemoteHostTabBar {
    let row = WindowTabRow()
    let history = HistoryButtons()
    private(set) var isShown = false
    var onShow: @MainActor (_ row: FrameworkElement?) -> Void = { _ in }
    var show: @MainActor (WindowItem) -> Void = { _ in }
    var leavePlace: @MainActor () -> Void = {}
    private let tabs = HostWindowTabs()
    private let model: RemoteHostModel
    private let log: QAEventLog
    private var shown: WindowItem?
    private var isCovered = false
    private var offersForward = true
    private var generation = 0

    init(model: RemoteHostModel, log: QAEventLog) {
        self.model = model
        self.log = log
        row.actions = WindowTabRow.Actions(
            select: { [weak self] in self?.select($0) },
            close: { [weak self] in self?.close($0) },
            closeOthers: { [weak self] in self?.closeOthers($0) },
            closeToRight: { [weak self] in self?.closeToRight($0) },
            move: { [weak self] in self?.tabs.move($0, before: $1) },
            reopenClosed: { [weak self] in self?.reopenClosed() },
            newTab: { [weak self] in self?.newTab() })
        history.goBack = { [weak self] in self?.goBack() }
        history.goForward = { [weak self] in self?.goForward() }
    }

    var interactive: [FrameworkElement] { history.interactive + (isShown ? row.interactive : []) }

    func note(_ item: WindowItem, isCovered: Bool, offersForward: Bool) {
        if let old = shown, item != old { tabs.noteShown(item, from: old) }
        shown = item
        self.isCovered = isCovered
        self.offersForward = offersForward
        follow()
    }

    func open(_ item: WindowItem, before: WindowItem? = nil) {
        guard isVisitable(item) else { return }
        tabs.open(item, before: before, shown: current)
        select(item)
    }

    func newTab() { open(.home) }

    func closeShown() {
        if isShown { close(current) }
    }

    var canReopenClosed: Bool { tabs.canReopenClosed(from: current, isVisitable: isVisitable) }

    func reopenClosed() {
        if let item = tabs.reopenClosed(shown: current, isVisitable: isVisitable) { show(item) }
    }

    func select(by offset: Int) {
        if isShown, let item = tabs.tab(by: offset, from: current) { select(item) }
    }

    func goBack() {
        if isCovered { return leavePlace() }
        if let item = tabs.goBack(from: current, isVisitable: isVisitable) { show(item) }
    }

    func goForward() {
        if offersForward, let item = tabs.goForward(from: current, isVisitable: isVisitable) { show(item) }
    }

    private var current: WindowItem { shown ?? .home }

    private func select(_ item: WindowItem) {
        if item != current { tabs.switching(to: item) }
        if item != current || isCovered { show(item) }
    }

    private func close(_ item: WindowItem) {
        if let next = tabs.close(item, shown: current) { select(next) }
    }

    private func closeOthers(_ item: WindowItem) {
        tabs.closeOthers(than: item)
        select(item)
    }

    private func closeToRight(_ item: WindowItem) {
        if let next = tabs.close(toTheRightOf: item, shown: current) { select(next) }
    }

    private func isVisitable(_ item: WindowItem) -> Bool {
        switch item {
        case let .session(id): model.sidebar.sessions.contains { $0.id == id }
        case .home: model.newTask != nil
        case .split, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: false
        }
    }

    private func follow() {
        generation += 1
        tabs.removeGone(shown: current, isThere: isVisitable)
        let reading = generation
        let (drawing, visits) = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, reading == self.generation else { return }
                self.follow()
            }
        }
        row.show(drawing ?? WindowTabRow.Drawing())
        history.show(visits)
        let count = drawing?.tabs.count ?? 0
        guard isShown != (drawing != nil) else { return }
        isShown = drawing != nil
        onShow(isShown ? row.view : nil)
        log.write("host window tabs: \(isShown ? "\(count) shown" : "hidden")")
    }

    private func read() -> (drawing: WindowTabRow.Drawing?, history: HistoryButtons.State) {
        let visits = HistoryButtons.State(canGoBack: isCovered || tabs.canGoBack(from: current, isVisitable: isVisitable),
                                          canGoForward: offersForward
                                              && tabs.canGoForward(from: current, isVisitable: isVisitable))
        guard !isCovered, tabs.showsStrip else { return (nil, visits) }
        let mirror = model.sidebar
        let drawn = WindowTabProjection.tabs(tabs.items, sessions: mirror.sessions, splits: [], details: mirror.details)
        return (WindowTabRow.Drawing(tabs: drawn, selection: current,
                                     canReopenClosed: canReopenClosed), visits)
    }
}
