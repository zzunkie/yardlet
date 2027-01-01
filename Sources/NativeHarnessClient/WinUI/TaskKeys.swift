import Foundation
import UWP
import WinSDK
import WinUI

struct RecordedPress {
    private var key: Int32?

    mutating func took(_ key: Int32) { self.key = key }

    mutating func ignores(_ key: Int32, isHeld: Bool) -> Bool {
        if isHeld, key == self.key { return true }
        self.key = nil
        return false
    }
}

@MainActor
final class TaskKeys {
    var shown: () -> (selection: WindowItem, session: SessionRecord?) = { (.home, nil) }
    var shownRemote: () -> RemoteTaskRef? = { nil }
    var activate: (WindowItem) -> Void = { _ in }
    var newTask: () -> Void = {}
    var openModelMenu: (@MainActor () -> Void)?
    var openSettings: (@MainActor () -> Void)?
    var toggleRail: (@MainActor () -> Void)?
    var newWindow: (@MainActor () -> Void)?
    var newTab: (@MainActor () -> Void)?
    var closeTab: (@MainActor () -> Void)?
    var reopenClosedTab: (@MainActor () -> Void)?
    var togglePinTab: (@MainActor () -> Void)?
    var canSelectTab: @MainActor () -> Bool = { false }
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
    var takeStray: (@MainActor () -> @MainActor () -> Void)?
    private var strayWhileAway: (control: Control, before: DependencyObject?, root: UIElement)?
    var titleButtons: [FrameworkElement] = []
    var goBack: (@MainActor () -> Void)?
    var goForward: (@MainActor () -> Void)?
    var openPalette: (_ focused: Control?) -> Void = { _ in }
    var isCovered: () -> Bool = { false }
    var findOnPage: () -> Bool = { false }
    var findNext: (_ backward: Bool) -> Bool = { _ in false }

    private let source: TaskSource
    private let splits: SplitStore?
    private let sidebar: TaskSidebar
    private let splitter: SidebarSplitter
    private let actions: TaskActions

    init(source: TaskSource, splits: SplitStore? = nil, sidebar: TaskSidebar, splitter: SidebarSplitter, actions: TaskActions) {
        self.source = source
        self.splits = splits
        self.sidebar = sidebar
        self.splitter = splitter
        self.actions = actions
        splitter.onLeave = { [weak self] in self?.focusMessage?() }
    }

    struct Recorder {
        let window: UInt64?
        let record: @MainActor (WindowsKeyChord) -> Void
    }

    static var recorders: [ObjectIdentifier: Recorder] = [:]
    private static var recorded = RecordedPress()

    func install(on element: UIElement) {
        element.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            if Self.recorded.ignores(args.key.rawValue, isHeld: args.keyStatus.wasKeyDown) {
                args.handled = true
                return
            }
            let press = Self.terminalPress(args.key.rawValue)
            if let recorder = Self.recorder(for: args.originalSource as? UIElement) {
                guard let press, !BrowserPanelCommand.isModifier(press), Self.isRecorded(press) else { return }
                args.handled = true
                Self.recorded.took(press.key)
                recorder.record(WindowsKeyChord(press))
                return
            }
            guard let press else { return }
            guard !self.isCovered() else {
                guard let zoom = Self.zoom(for: press) else { return }
                args.handled = true
                return zoom()
            }
            let focused = args.originalSource as? Control
            if WebPageKeys.takeInPanel(press, isHeld: args.keyStatus.wasKeyDown) {
                args.handled = true
                return
            }
            if TerminalGridView.isInput(focused),
               TerminalKeys.keepsFromWindow(press, table: WindowsShortcutPreferences.shared.table) { return }
            if focused is TextBox, ComposerMarkdownKeys.keeps(WindowsKeyChord(press)) { return }
            guard let action = self.action(for: press, typing: focused is TextBox || focused is PasswordBox
                                               || (focused is RichEditBox && NewDesign.shows(.notes)),
                                           focused: focused) else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown || !Self.actsOnce(press) { action() }
        }
        element.gotFocus.addHandler { _, args in
            if (args?.originalSource as? Control)?.focusState == .pointer { WindowKeyboard.pointerFocused() }
        }
        followStrayKeyboard(in: element)
    }

    private static func recorder(for element: UIElement?) -> Recorder? {
        guard !recorders.isEmpty else { return nil }
        let window = window(of: element)
        return recorders.values.first { $0.window == window }
    }

    static func window(of element: UIElement?) -> UInt64? {
        element?.xamlRoot?.contentIslandEnvironment?.appWindowId.value
    }

    static func actsOnce(_ press: TerminalKeys.Press) -> Bool {
        WindowsShortcutPreferences.shared.table.actsOnce(WindowsKeyChord(press))
    }

    static func isRecorded(_ press: TerminalKeys.Press) -> Bool {
        let chord = WindowsKeyChord(press)
        if chord.key == WindowsKeyChord.tab { return chord.control || chord.alt }
        return !chord.isPlain || (chord.key != WindowsKeyChord.enter && chord.key != WindowsKeyChord.space)
    }

    func take(_ press: TerminalKeys.Press) -> Bool {
        guard !isCovered(), let action = action(for: press, typing: true, focused: nil) else { return false }
        action()
        return true
    }

    private static func zoom(for press: TerminalKeys.Press) -> (@MainActor () -> Void)? {
        WindowsShortcutPreferences.shared.table.commands(for: WindowsKeyChord(press), in: .window).lazy.compactMap(zoom).first
    }

    private static func zoom(_ command: WindowsShortcut) -> (@MainActor () -> Void)? {
        switch command {
        case .zoomIn: { InterfaceScale.shared.zoomIn() }
        case .zoomOut: { InterfaceScale.shared.zoomOut() }
        case .actualSize: { InterfaceScale.shared.actualSize() }
        default: nil
        }
    }

    private func action(for press: TerminalKeys.Press, typing: Bool, focused: Control?) -> (@MainActor () -> Void)? {
        let chord = WindowsKeyChord(press)
        if chord.isPlain, press.key == UWP.VirtualKey.goBack.rawValue { return goBack }
        if chord.isPlain, press.key == UWP.VirtualKey.goForward.rawValue { return goForward }
        for command in WindowsShortcutPreferences.shared.table.commands(for: chord, in: .window) {
            if typing, press.key == UWP.VirtualKey.f2.rawValue, command == .rename { continue }
            if let action = action(for: command, focused: focused) { return action }
        }
        return WindowsFixedKey.saveFile.chords.contains(chord) ? panel()?.saveFile : nil
    }

    private func action(for command: WindowsShortcut, focused: Control?) -> (@MainActor () -> Void)? {
        switch command.standing(canSelectTab: canSelectTab()) {
        case .settings: openSettings
        case .palette: { [weak self] in self?.openPalette(focused) }
        case .help: { _ = WindowsBrowser.open(YardletProduct.helpURL) }
        case .newTask: { [weak self] in self?.newTask() }
        case .newWindow: newWindow
        case .toggleSidebar: { [weak self] in self?.splitter.toggle() }
        case .searchTasks: { [weak self] in self?.searchTasks() }
        case .conversationFind: { [weak self] in
            if let self, self.panel()?.openFind() != true, !self.findOnPage() { self.searchTasks() }
        }
        case .nextResult: { [weak self] in self?.goToResult(backward: false) }
        case .previousResult: { [weak self] in self?.goToResult(backward: true) }
        case .previousTask: { [weak self] in self?.go(\.previousRow) }
        case .nextTask: { [weak self] in self?.go(\.nextRow) }
        case .toggleActivityView: { [weak self] in
            if let self { self.sidebar.toggleActivity(in: self.splitter) }
        }
        case let .pinnedRow(number): { [weak self] in self?.showPinned(number - 1) }
        case .nextTaskNeedingAttention, .togglePinned, .markUnread, .rename, .archive: taskAction(for: command, focused: focused)
        case .openModelMenu: openModelMenu
        case .back: goBack
        case .forward: goForward
        case .newTab: newTab
        case .closeTab: panel()?.closeFile ?? closeTab
        case .reopenClosedTab: reopenClosedTab
        case .togglePinTab: togglePinTab
        case .nextTab: tabAction(1)
        case .previousTab: tabAction(-1)
        case .zoomIn, .zoomOut, .actualSize: Self.zoom(command)
        case .toggleSessionRail: toggleRail
        case .toggleSidePanel: panelAction { $0.toggle() }
        case .surfaceChat: panelAction(toMessage: true) { $0.closeForMessage() }
        case .surfaceReview: panelAction { $0.toggle(.review) }
        case .surfaceBrowser: panelAction { $0.toggle(.browser) }
        case .toggleTerminal, .surfaceTerminal: terminalAction()
        default: panes.flatMap { paneAction(for: command, panes: $0) }
        }
    }

    private func searchTasks() {
        splitter.show()
        sidebar.focusSearch()
    }

    private func goToResult(backward: Bool) {
        if panel()?.findNext(backward: backward) != true { _ = findNext(backward) }
    }

    private func tabAction(_ offset: Int) -> (@MainActor () -> Void)? {
        guard let selectTab else { return nil }
        return { selectTab(offset) }
    }

    private func terminalAction() -> (@MainActor () -> Void)? {
        guard let terminal = panel()?.terminal else { return nil }
        return { terminal.toggle() }
    }

    private func perform(_ command: WindowsShortcut, on item: WindowItem) {
        switch item {
        case let .session(id): actions.perform(command, on: id)
        case let .split(id): actions.perform(command, onSplit: id)
        case let .remoteTask(ref): sidebar.hostActions(ref.hostID)?.perform(command, on: ref.taskID)
        case .home, .personalAgent, .bot, .mail, .calendar, .notes: break
        }
    }

    private var takesTaskPress: Bool {
        sidebar.rowPlace.takesPress && NewPlace(appeared: splits?.shownTaskRemovedAt).takesPress
    }

    private func taskAction(for command: WindowsShortcut, focused: Control?) -> (@MainActor () -> Void)? {
        if command == .markUnread || command == .rename, !source.managesTasks { return nil }
        return { [weak self] in
            guard let self, command == .nextTaskNeedingAttention || self.takesTaskPress else { return }
            guard command == .nextTaskNeedingAttention || self.source.reachesTasks else { return self.actions.tellAway() }
            if command != .nextTaskNeedingAttention, let place = self.sidebar.keyboardPlace(of: focused) {
                if case let .row(item) = place { self.perform(command, on: item) }
                return
            }
            let targets = self.targets()
            if command != .nextTaskNeedingAttention, targets.pin == nil || command != .togglePinned, let remote = self.shownRemote() {
                return self.perform(command, on: .remoteTask(remote))
            }
            switch command {
            case .nextTaskNeedingAttention:
                if let id = targets.sessionNeedingAttention { self.activate(.session(id)) }
            case .togglePinned:
                switch targets.pin {
                case let .session(id, _)?: self.actions.togglePinned(id)
                case let .split(id, _)?: self.actions.togglePinnedSplit(id)
                case nil: break
                }
            case .markUnread:
                if let id = targets.markUnread { self.actions.markUnread(id) }
            case .rename:
                if let id = targets.archive { self.actions.rename(id) }
            default:
                if let id = targets.archive { self.actions.archive(id) }
            }
        }
    }

    private func paneAction(for command: WindowsShortcut, panes: Panes) -> (@MainActor () -> Void)? {
        switch command {
        case .splitRight: { panes.split(.right) }
        case .splitDown: { panes.split(.down) }
        case .closePane: { panes.close() }
        case .maximizePane: { panes.toggleMaximized() }
        case .focusLeft: { panes.moveFocus(.left) }
        case .focusRight: { panes.moveFocus(.right) }
        case .focusUp: { panes.moveFocus(.up) }
        case .focusDown: { panes.moveFocus(.down) }
        default: nil
        }
    }

    private static let strayPauses: [Swift.Duration] = [.milliseconds(50), .milliseconds(150), .milliseconds(400), .seconds(1), .seconds(2)]

    private func followStrayKeyboard(in root: UIElement) {
        root.gettingFocus.addHandler { [weak self] sender, args in
            guard let self, let args, let root = sender as? UIElement, args.direction == .none,
                  let next = args.newFocusedElement as? Control, !self.isHandedOn(from: args.oldFocusedElement),
                  self.getsStrays(next, isPointer: args.focusState == .pointer) else { return }
            let before = args.oldFocusedElement
            Task { @MainActor in
                guard next.focusState != .unfocused else {
                    if let window = Self.window(of: root), !WindowKeyboard.isIn(window) { self.strayWhileAway = (next, before, root) }
                    return
                }
                await self.bringBack(from: next, before: before, in: root)
            }
        }
    }

    private func bringBack(from stray: Control, before: DependencyObject?, in root: UIElement) async {
        guard stray.focusState != .unfocused, !Self.isShown(before, in: root) else { return }
        let give = takeStray?() ?? { [weak self] in self?.focusMessage?() }
        give()
        for pause in Self.strayPauses {
            try? await Task.sleep(for: pause)
            guard stray.focusState != .unfocused else { return }
            give()
        }
    }

    func windowCameForward(by activation: WindowActivationState?) {
        guard let missed = strayWhileAway else { return }
        strayWhileAway = nil
        guard activation == .codeActivated else { return }
        Task { @MainActor [weak self] in
            await self?.bringBack(from: missed.control, before: missed.before, in: missed.root)
        }
    }

    private func isHandedOn(from before: DependencyObject?) -> Bool {
        guard NewDesign.shows(.titleBar), let before = before as? Control else { return false }
        return titleButtons.contains { $0 == before }
    }

    private func getsStrays(_ control: Control, isPointer: Bool) -> Bool {
        if let slider = control as? Slider { return DividerSlider.isDivider(slider) }
        return !isPointer && titleButtons.contains { $0 == control }
    }

    private static func isShown(_ element: DependencyObject?, in root: UIElement) -> Bool {
        guard (element as? Control)?.isEnabled != false else { return false }
        var above = element
        while let part = above {
            if (part as? UIElement)?.visibility == .collapsed { return false }
            if part == root { return true }
            above = try? VisualTreeHelper.getParent(part)
        }
        return false
    }

    private func panelAction(toMessage: Bool = false,
                             _ change: @escaping @MainActor (TaskSidePanel) -> Void) -> (@MainActor () -> Void)? {
        guard let panel = panel() else { return nil }
        return { [weak self] in
            panel.takesKeyboard(after: { change(panel) }, toMessage: toMessage, orElse: { self?.focusMessage?() })
        }
    }

    private func showPinned(_ index: Int) {
        if let item = sidebar.pinnedItem(at: index) { activate(item) }
    }

    private func targets() -> TaskCommandTargets {
        let (selection, session) = shown()
        let lists = source.lists(splits: splits)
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
    static var isTabDown: Bool { isDown(VK_TAB) }

    static func chord(_ key: UWP.VirtualKey) -> WindowsKeyChord? { terminalPress(key.rawValue).map(WindowsKeyChord.init) }

    static func command(_ key: UWP.VirtualKey, in scope: WindowsShortcut.Scope) -> WindowsShortcut? {
        chord(key).flatMap { WindowsShortcutPreferences.shared.table.commands(for: $0, in: scope).first }
    }

    static func terminalPress(_ key: Int32) -> TerminalKeys.Press? {
        guard !isDown(VK_RMENU) || !isDown(VK_LCONTROL) else { return nil }
        return TerminalKeys.Press(key: key, control: isControlDown, shift: isShiftDown, alt: isAltDown)
    }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
