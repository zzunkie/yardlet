import Foundation
import UWP
import WinSDK
import WinUI

@MainActor
final class TaskKeys {
    var shown: () -> (selection: WindowItem, session: SessionRecord?) = { (.home, nil) }
    var activate: (WindowItem) -> Void = { _ in }
    var newTask: () -> Void = {}
    var openModelMenu: (() -> Void)?
    var openSettings: (() -> Void)?
    var toggleRail: (() -> Void)?
    var newTab: (@MainActor () -> Void)?
    var closeTab: (@MainActor () -> Void)?
    var reopenClosedTab: (@MainActor () -> Void)?
    var selectTab: (@MainActor (_ offset: Int) -> Void)?
    struct Panes {
        var split: @MainActor (SplitDirection) -> Void
        var close: @MainActor () -> Void
        var toggleMaximized: @MainActor () -> Void
        var moveFocus: @MainActor (PaneFocusDirection) -> Void
    }

    var panes: Panes?
    var panel: @MainActor () -> TaskSidePanel? = { nil }
    var focusMessage: (@MainActor () -> Void)?
    var goBack: (@MainActor () -> Void)?
    var goForward: (@MainActor () -> Void)?
    var openPalette: (_ focused: Control?) -> Void = { _ in }
    var isCovered: () -> Bool = { false }
    var findOnPage: () -> Bool = { false }
    var findNext: (_ backward: Bool) -> Bool = { _ in false }

    private let source: TaskSource
    private let sidebar: TaskSidebar
    private let splitter: SidebarSplitter
    private let actions: TaskActions

    init(source: TaskSource, sidebar: TaskSidebar, splitter: SidebarSplitter, actions: TaskActions) {
        self.source = source
        self.sidebar = sidebar
        self.splitter = splitter
        self.actions = actions
    }

    func install(on element: UIElement) {
        element.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !self.isCovered() else { return }
            let focused = args.originalSource as? Control
            if let press = Self.terminalPress(args.key.rawValue), WebPageKeys.takeInPanel(press) {
                args.handled = true
                return
            }
            if TerminalGridView.isInput(focused), let press = Self.terminalPress(args.key.rawValue),
               TerminalKeys.keepsFromWindow(press) { return }
            guard let action = self.action(for: args.key, typing: focused is TextBox || focused is PasswordBox,
                                           focused: focused) else { return }
            args.handled = true
            action()
        }
    }

    func take(_ press: TerminalKeys.Press) -> Bool {
        guard !isCovered(), let action = action(for: UWP.VirtualKey(rawValue: press.key), typing: true, focused: nil) else {
            return false
        }
        action()
        return true
    }

    private func action(for key: UWP.VirtualKey, typing: Bool, focused: Control?) -> (@MainActor () -> Void)? {
        let control = Self.isDown(VK_CONTROL), shift = Self.isDown(VK_SHIFT), alt = Self.isDown(VK_MENU)
        if alt, Self.isDown(VK_RMENU) { return nil }
        if control, let panes, let action = paneAction(for: key, shift: shift, alt: alt, panes: panes) { return action }
        if alt, !control, !shift, (49...57).contains(key.rawValue) {
            return { [weak self] in self?.showPinned(Int(key.rawValue) - 49) }
        }
        switch (key.rawValue, control, shift, alt) {
        case (UWP.VirtualKey.n.rawValue, true, false, false):
            return { [weak self] in self?.newTask() }
        case (219, true, true, false):
            return { [weak self] in self?.go(\.previousRow) }
        case (221, true, true, false):
            return { [weak self] in self?.go(\.nextRow) }
        case (UWP.VirtualKey.a.rawValue, true, false, true):
            return { [weak self] in
                guard let self, let id = self.targets().sessionNeedingAttention else { return }
                self.activate(.session(id))
            }
        case (UWP.VirtualKey.p.rawValue, true, false, true):
            return { [weak self] in
                switch self?.targets().pin {
                case let .session(id, _)?: self?.actions.togglePinned(id)
                case let .split(id, _)?: self?.actions.togglePinnedSplit(id)
                case nil: break
                }
            }
        case (UWP.VirtualKey.u.rawValue, true, false, true):
            return { [weak self] in
                guard let self else { return }
                self.sidebar.toggleActivity(in: self.splitter)
            }
        case (UWP.VirtualKey.u.rawValue, true, true, false) where source.managesTasks:
            return { [weak self] in
                guard let self, let id = self.targets().markUnread else { return }
                self.actions.markUnread(id)
            }
        case (UWP.VirtualKey.a.rawValue, true, true, false):
            return { [weak self] in
                guard let self, let id = self.targets().archive else { return }
                self.actions.archive(id)
            }
        case (UWP.VirtualKey.m.rawValue, true, true, false):
            guard openModelMenu != nil else { return nil }
            return { [weak self] in self?.openModelMenu?() }
        case (UWP.VirtualKey.i.rawValue, true, false, true):
            guard toggleRail != nil else { return nil }
            return { [weak self] in self?.toggleRail?() }
        case (UWP.VirtualKey.t.rawValue, true, false, false):
            return newTab
        case (UWP.VirtualKey.w.rawValue, true, false, false):
            return closeTab
        case (UWP.VirtualKey.t.rawValue, true, true, false):
            return reopenClosedTab
        case (UWP.VirtualKey.tab.rawValue, true, _, false):
            guard selectTab != nil else { return nil }
            return { [weak self] in self?.selectTab?(shift ? -1 : 1) }
        case (UWP.VirtualKey.pageUp.rawValue, true, false, false), (UWP.VirtualKey.pageDown.rawValue, true, false, false):
            guard selectTab != nil else { return nil }
            return { [weak self] in self?.selectTab?(key == .pageUp ? -1 : 1) }
        case (UWP.VirtualKey.left.rawValue, false, false, true), (UWP.VirtualKey.goBack.rawValue, false, false, false):
            return goBack
        case (UWP.VirtualKey.right.rawValue, false, false, true), (UWP.VirtualKey.goForward.rawValue, false, false, false):
            return goForward
        case (UWP.VirtualKey.k.rawValue, true, false, false):
            return { [weak self] in self?.openPalette(focused) }
        case (UWP.VirtualKey.b.rawValue, true, false, false), (220, true, false, false):
            return { [weak self] in self?.splitter.toggle() }
        case (UWP.VirtualKey.f.rawValue, true, false, false):
            return { [weak self] in
                guard let self, !self.findOnPage() else { return }
                self.splitter.show()
                self.sidebar.focusSearch()
            }
        case (UWP.VirtualKey.f.rawValue, true, true, false):
            return { [weak self] in
                self?.splitter.show()
                self?.sidebar.focusSearch()
            }
        case (UWP.VirtualKey.f3.rawValue, false, _, false):
            return { [weak self] in _ = self?.findNext(shift) }
        case (UWP.VirtualKey.f1.rawValue, false, false, false):
            return { _ = WindowsBrowser.open(YardletProduct.helpURL) }
        case (187, true, _, false), (UWP.VirtualKey.add.rawValue, true, false, false):
            return { InterfaceScale.shared.zoomIn() }
        case (189, true, false, false), (UWP.VirtualKey.subtract.rawValue, true, false, false):
            return { InterfaceScale.shared.zoomOut() }
        case (UWP.VirtualKey.number0.rawValue, true, false, false), (UWP.VirtualKey.numberPad0.rawValue, true, false, false):
            return { InterfaceScale.shared.actualSize() }
        case (UWP.VirtualKey.number1.rawValue, true, false, false):
            return panelAction { $0.closeAll() }
        case (UWP.VirtualKey.number2.rawValue, true, false, false):
            return panelAction { $0.toggle(.review) }
        case (UWP.VirtualKey.number4.rawValue, true, false, false):
            return panelAction { $0.toggle(.browser) }
        case (UWP.VirtualKey.b.rawValue, true, false, true):
            return panelAction { $0.toggle() }
        case (UWP.VirtualKey.j.rawValue, true, false, false), (192, true, false, false):
            guard let terminal = panel()?.terminal else { return nil }
            return { terminal.toggle() }
        case (188, true, false, false):
            guard openSettings != nil else { return nil }
            return { [weak self] in self?.openSettings?() }
        case (UWP.VirtualKey.f2.rawValue, false, false, false) where !typing && source.managesTasks:
            return { [weak self] in
                guard let self, let id = self.targets().archive else { return }
                self.actions.rename(id)
            }
        default:
            return nil
        }
    }

    private func paneAction(for key: UWP.VirtualKey, shift: Bool, alt: Bool, panes: Panes) -> (@MainActor () -> Void)? {
        switch (key, shift, alt) {
        case (.d, true, _): { panes.split(alt ? .down : .right) }
        case (.w, false, true): { panes.close() }
        case (.enter, false, true): { panes.toggleMaximized() }
        case (.left, false, true): { panes.moveFocus(.left) }
        case (.right, false, true): { panes.moveFocus(.right) }
        case (.up, false, true): { panes.moveFocus(.up) }
        case (.down, false, true): { panes.moveFocus(.down) }
        default: nil
        }
    }

    private func panelAction(_ change: @escaping @MainActor (TaskSidePanel) -> Void) -> (@MainActor () -> Void)? {
        guard let panel = panel() else { return nil }
        return { [weak self] in
            change(panel)
            if panel.state.mode == nil { self?.focusMessage?() }
        }
    }

    private func showPinned(_ index: Int) {
        let lists = source.lists()
        let rows = SidebarProjection.layout(
            visibleGroups: lists.groups, allGroups: lists.groups, chats: lists.chats, splits: lists.splits,
            isFiltering: false, archivedParents: lists.archivedParents).pinned.flatMap(\.rowsWithChildren)
        guard rows.indices.contains(index) else { return }
        activate(rows[index].id)
    }

    private func targets() -> TaskCommandTargets {
        let (selection, session) = shown()
        let lists = source.lists()
        return TaskCommandTargets.make(
            layout: sidebar.layout, selection: selection, shownSession: session,
            sidebarSessions: lists.groups.flatMap(\.sessions) + lists.chats, splits: lists.splits, details: lists.details,
            shellBusy: lists.shellBusy)
    }

    private func go(_ row: KeyPath<TaskCommandTargets, WindowItem?>) {
        guard let item = targets()[keyPath: row] else { return }
        activate(item)
    }

    static var isControlDown: Bool { isDown(VK_CONTROL) }
    static var isShiftDown: Bool { isDown(VK_SHIFT) }
    static var isAltDown: Bool { isDown(VK_MENU) }

    static func terminalPress(_ key: Int32) -> TerminalKeys.Press? {
        guard !isDown(VK_RMENU) else { return nil }
        return TerminalKeys.Press(key: key, control: isControlDown, shift: isShiftDown, alt: isAltDown)
    }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
