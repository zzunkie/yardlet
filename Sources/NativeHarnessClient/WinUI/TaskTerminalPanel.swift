import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskTerminalPanel {
    struct Target: Equatable {
        let id: UUID
        let folder: URL
        let additionalFolders: [URL]
        var hostTaskID: String?

        @MainActor var taskID: UUID? { id == TaskWorkspaceStore.draftID || hostTaskID != nil ? nil : id }

        func contains(_ folder: URL) -> Bool {
            hostTaskID != nil || ([self.folder] + additionalFolders).contains { Project.isSamePath($0, folder) }
        }
    }

    struct Places {
        let layout: @MainActor (Target) -> TaskWorkspaceState?
        let terminals: @MainActor (Target) -> TaskWorkspaceState?
        var note: @MainActor () -> String? = { nil }

        init(layout: @escaping @MainActor (Target) -> TaskWorkspaceState?,
             terminals: @escaping @MainActor (Target) -> TaskWorkspaceState?,
             note: @escaping @MainActor () -> String? = { nil }) {
            self.layout = layout
            self.terminals = terminals
            self.note = note
        }

        init(_ store: TaskWorkspaceStore) {
            self.init(layout: { store.state(for: $0.id) }, terminals: { store.state(for: $0.id) })
        }
    }

    private struct Drawing: Equatable {
        struct Tab: Equatable {
            let id: UUID
            let title: String
            let status: String?
            let hasFailed: Bool
        }

        var tabs: [Tab] = []
        var shown: UUID?
        var split: UUID?
        var hasStarted = false
        var outsideFolder: URL?
        var height = TaskWorkspaceSizes.defaultTerminalHeight
        var handoff: TerminalCommandRequest?
        var note: String?
    }

    private static let handleHeight: Double = 6
    static let glyph = "\u{E756}"

    let view = Grid()
    var onState: @MainActor () -> Void = {}
    var onLeave: @MainActor () -> Void = {}
    var windowHandle: @MainActor () -> UInt64 = { 0 }
    var isBesidePanel: @MainActor () -> Bool = { false }
    var attachSelection: (@MainActor (_ selection: String, _ title: String) -> Void)?
    let sideView = Border()
    var isOffered = true {
        didSet {
            guard isOffered != oldValue else { return }
            read()
            onState()
        }
    }
    private(set) var isShown = false
    private var isInSidePanel = false
    private var location = TerminalLocation.current()
    nonisolated(unsafe) private var changes: (any NSObjectProtocol)?
    private let places: Places
    private let log: QAEventLog
    private let handle = Border()
    private let line = Border()
    private let slider = DividerSlider(.vertical, name: L10n.string("Resize terminal"))
    private var isDividerFocused = false
    private let panel = Grid()
    private let tabRow = StackPanel()
    private let split = ComposerParts.iconButton("\u{E745}", name: L10n.string("Split Terminal"), size: 12,
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let hide = ComposerParts.iconButton("\u{E711}", name: L10n.string("Hide terminal"), size: 11,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let notice = Grid()
    private let noticeText = ComposerParts.label("", size: 12)
    private let noticeButton = Button()
    private let screens = TerminalHalves()
    private let note = ComposerParts.label("", size: 11.5, color: WindowsTheme.secondaryText)
    private let start = Button()
    private var grids: [UUID: TerminalGridView] = [:]
    private var placed: [UUID] = []
    private var target: Target?
    private var drawing = Drawing()
    private var reads = 0
    private var dragStart: (y: Double, height: Double)?
    private var runningHandoff: TerminalCommandRequest.ID?
    private var keyboardWanted: ContinuousClock.Instant?
    private static let keyboardPatience = Duration.seconds(3)

    convenience init(above: UIElement, workspaces: TaskWorkspaceStore, log: QAEventLog) {
        self.init(above: above, places: Places(workspaces), log: log)
    }

    init(above: UIElement, places: Places, log: QAEventLog) {
        self.places = places
        self.log = log
        for height in [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(above)
        makeHandle()
        makePanel()
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        handle.visibility = .collapsed
        panel.visibility = .collapsed
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followLocation() }
        }
    }

    deinit {
        if let changes { NotificationCenter.default.removeObserver(changes) }
    }

    func show(_ target: Target?) {
        guard target != self.target else { return }
        if target?.id != self.target?.id { leaveScreens() }
        self.target = target
        relocate()
        read()
    }

    func shownInSidePanel() {
        read()
        focus()
    }

    func willLeaveSidePanel() {
        if let workspace { endFinished(workspace) }
    }

    private func followLocation() {
        guard TerminalLocation.current() != location else { return }
        location = .current()
        log.write("terminal: moves to the \(location.rawValue)")
        relocate()
        read()
    }

    private func relocate() {
        guard isOffered, let layout else { return }
        let next = TaskSurfaceNavigationProjection.relocatingTerminal(layout.panels, to: location)
        if next != layout.panels { layout.setPanels(next) }
    }

    func toggle() {
        guard isOffered, let layout, let workspace else { return }
        let next = TaskSurfaceNavigationProjection.toggledPanelState(
            current: layout.panels, targetID: TaskSurfaceNavigationProjection.terminalID, terminalLocation: location)
        let opens = next.showsTerminal
        if !opens { endFinished(workspace) }
        layout.setPanels(next)
        workspace.terminalStartRequested = opens
        log.write("terminal: \(opens ? "shown" : "hidden")")
        read()
        if opens { focus() } else { onLeave() }
    }

    func run(_ command: String) {
        guard let workspace, let target else { return }
        workspace.handOffToTerminal(command, in: target.folder, launch: .userLoginShell(), taskID: target.taskID)
        guard layout?.panels.showsTerminal == true else { return toggle() }
        read()
        focus()
    }

    func focus() {
        guard isShown else { return }
        if drawing.hasStarted, let grid = drawing.shown.flatMap({ grids[$0] }) {
            keyboardWanted = nil
            Task { grid.focus() }
        } else {
            keyboardWanted = .now + Self.keyboardPatience
            _ = try? start.focus(.programmatic)
        }
    }

    private var layout: TaskWorkspaceState? { target.flatMap(places.layout) }

    private var workspace: TaskWorkspaceState? { target.flatMap(places.terminals) }

    private func session(_ id: UUID?) -> NativeTerminalSession? {
        workspace?.terminals.first { $0.id == id }
    }

    private func read() {
        reads += 1
        let read = reads
        let target = target
        let next: Drawing? = withObservationTracking {
            guard isOffered, let target, let layout, layout.panels.showsTerminal, let workspace else { return nil }
            return draw(workspace, target, height: layout.layout.terminalHeight)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.read()
            }
        }
        if next != nil { place(inSidePanel: layout?.panels.trailingSurfaceID == TaskSurfaceNavigationProjection.terminalID) }
        if let next { apply(next) }
        if isShown != (next != nil) {
            isShown = next != nil
            handle.visibility = isShown && !isInSidePanel ? .visible : .collapsed
            panel.visibility = isShown ? .visible : .collapsed
            if !isShown { leaveScreens() }
            onState()
        }
        fit()
    }

    private func place(inSidePanel: Bool) {
        guard inSidePanel != isInSidePanel else { return }
        leaveScreens()
        isInSidePanel = inSidePanel
        if inSidePanel {
            var index: UInt32 = 0
            if view.children.indexOf(panel, &index) { view.children.removeAt(index) }
            panel.height = .nan
            sideView.child = panel
        } else {
            sideView.child = nil
            view.children.append(panel)
        }
        hide.visibility = inSidePanel ? .collapsed : .visible
        handle.visibility = isShown && !inSidePanel ? .visible : .collapsed
    }

    private func draw(_ workspace: TaskWorkspaceState, _ target: Target, height: Double) -> Drawing {
        _ = workspace.terminalRevision
        let shown = workspace.terminal(in: target.folder, launch: .userLoginShell(), taskID: target.taskID)
        if workspace.terminalStartRequested || workspace.terminalHandoff != nil {
            shown.start()
            workspace.splitTerminal?.start()
        }
        let sessions = workspace.terminals
        let titles = TerminalTabTitle.titles(for: sessions)
        let isOutside = shown.hasShell && !target.contains(shown.workspaceURL)
            && shown.dismissedFolderNotice.map { !Project.isSamePath($0, target.folder) } ?? true
        return Drawing(
            tabs: sessions.map { session in
                Drawing.Tab(id: session.id, title: titles[ObjectIdentifier(session)] ?? TerminalTabTitle.defaultTitle(of: session),
                            status: session.actionError ?? session.hostStatus
                                ?? (session.isRunning || !session.hasShell ? nil : session.statusText),
                            hasFailed: session.actionError != nil || session.exitCode.map { $0 != 0 } ?? false)
            },
            shown: shown.id, split: workspace.splitTerminal?.id, hasStarted: shown.hasShell,
            outsideFolder: isOutside ? shown.workspaceURL : nil, height: height,
            handoff: workspace.terminalHandoff, note: places.note())
    }

    private func apply(_ next: Drawing) {
        let before = drawing
        drawing = next
        if next.tabs != before.tabs || next.shown != before.shown || next.split != before.split { drawTabs() }
        screens.name(Dictionary(uniqueKeysWithValues: next.tabs.map { ($0.id, .init(title: $0.title, status: $0.status)) }))
        let isSplit = next.split != nil
        split.isEnabled = next.hasStarted
        let title = L10n.string(isSplit ? "Unsplit Terminal" : "Split Terminal")
        try? AutomationProperties.setName(split, title)
        try? ToolTipService.setToolTip(split, title)
        start.visibility = next.hasStarted ? .collapsed : .visible
        placeScreens(next.hasStarted ? [next.shown, next.split].compactMap { $0 } : [])
        notice.visibility = next.outsideFolder == nil ? .collapsed : .visible
        if let folder = next.outsideFolder, let target {
            noticeText.text = L10n.format("This terminal opened in %@, outside the task's folder.", folder.lastPathComponent)
            noticeButton.content = L10n.format("Restart in %@", target.folder.lastPathComponent)
        }
        if next.note != before.note {
            note.text = next.note ?? ""
            note.visibility = next.note == nil ? .collapsed : .visible
        }
        if let handoff = next.handoff { run(handoff) }
    }

    private func run(_ handoff: TerminalCommandRequest) {
        guard runningHandoff != handoff.id, let workspace, let session = session(drawing.shown) else { return }
        runningHandoff = handoff.id
        Task {
            if !session.isRunning { session.restart() }
            let ran = await session.runWhenReady(handoff.command)
            log.write("terminal: command \(ran ? "sent" : "not sent")")
            workspace.finishTerminalHandoff(handoff.id)
        }
    }

    private func placeScreens(_ ids: [UUID]) {
        let open = Set(drawing.tabs.map(\.id))
        for id in grids.keys where !open.contains(id) { grids.removeValue(forKey: id)?.detach() }
        guard ids != placed else { return }
        for id in placed where !ids.contains(id) { grids[id]?.detach() }
        let shown = ids.compactMap { id in grid(id).map { (id: id, grid: $0) } }
        screens.show(shown.map { ($0.id, $0.grid.view) }, isStacked: isInSidePanel)
        for (id, grid) in shown where !placed.contains(id) { grid.attach() }
        placed = ids
        log.write("terminal: \(ids.count) on screen")
        let wanted = keyboardWanted.map { .now < $0 } == true ? drawing.shown : nil
        if !ids.isEmpty { keyboardWanted = nil }
        for id in ids {
            guard let session = session(id), session.focusesWhenShown || id == wanted, let grid = grids[id] else { continue }
            session.focusesWhenShown = false
            Task { grid.focus() }
        }
    }

    private func grid(_ id: UUID) -> TerminalGridView? {
        if let grid = grids[id] { return grid }
        guard let session = session(id) else { return nil }
        let grid = TerminalGridView(session: session)
        grid.windowHandle = { [weak self] in self?.windowHandle() ?? 0 }
        grid.canOpenLink = { session.leads(to: $0) }
        grid.openLink = { session.open($0) { _ = WindowsBrowser.openLink($0) } }
        if attachSelection != nil {
            grid.attachSelection = { [weak self] selection in
                guard let self else { return }
                let title = self.drawing.tabs.first { $0.id == id }?.title ?? ""
                self.attachSelection?(selection, title)
            }
        }
        grids[id] = grid
        return grid
    }

    private func leaveScreens() {
        for id in placed { grids[id]?.detach() }
        screens.show([], isStacked: isInSidePanel)
        grids = [:]
        placed = []
        keyboardWanted = nil
        drawing = Drawing()
        tabRow.children.clear()
    }

    private func endFinished(_ workspace: TaskWorkspaceState) {
        for session in workspace.terminals where session.hasShell && !session.isRunning { session.end() }
    }
}

extension TaskTerminalPanel {
    private func makeHandle() {
        line.height = 1
        line.verticalAlignment = .center
        drawLine()
        handle.height = Self.handleHeight
        handle.background = SidebarStyle.clear
        let parts = Grid()
        for part in [line, slider.view] as [FrameworkElement] { parts.children.append(part) }
        handle.child = parts
        slider.onMove = { [weak self] in self?.resize(to: $0) }
        slider.onFocus = { [weak self] in
            self?.isDividerFocused = $0
            self?.drawLine()
        }
        try? Grid.setRow(handle, 1)
        view.children.append(handle)
        handle.pointerEntered.addHandler { [weak self] _, _ in
            self?.line.background = WindowsTheme.strongSeparator.brush
            SidebarSplitter.showResizeCursor(.vertical)
        }
        handle.pointerExited.addHandler { [weak self] _, _ in
            guard let self, self.dragStart == nil else { return }
            self.drawLine()
        }
        handle.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.view), point.properties.isLeftButtonPressed,
                  (try? self.handle.capturePointer(args.pointer)) == true else { return }
            self.dragStart = (Double(point.position.y), self.panel.height)
            args.handled = true
        }
        handle.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            SidebarSplitter.showResizeCursor(.vertical)
            guard let start = self.dragStart, let point = try? args.getCurrentPoint(self.view) else { return }
            self.dragged(to: start.height - (Double(point.position.y) - start.y))
            args.handled = true
        }
        handle.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.dragStart != nil else { return }
            _ = try? self.handle.releasePointerCapture(args.pointer)
            self.dragStart = nil
            args.handled = true
        }
        handle.pointerCaptureLost.addHandler { [weak self] _, _ in
            self?.dragStart = nil
            self?.drawLine()
        }
        handle.doubleTapped.addHandler { [weak self] _, _ in
            self?.layout?.layout.terminalHeight = TaskWorkspaceSizes.defaultTerminalHeight
        }
    }

    private func drawLine() {
        line.background = (isDividerFocused ? WindowsTheme.accent : WindowsTheme.separator).brush
    }

    private func dragged(to height: Double) {
        guard layout != nil else { return }
        guard height >= TaskWorkspaceSizes.terminalClosingHeight else {
            dragStart = nil
            _ = try? handle.releasePointerCaptures()
            return toggle()
        }
        resize(to: height)
    }

    private func resize(to height: Double) {
        layout?.layout.terminalHeight = fitting(height)
    }

    private func fitting(_ height: Double) -> Double {
        TaskWorkspaceSizes.terminalHeight(height, available: view.actualHeight, isBesidePanel: isBesidePanel())
    }

    private func fit() {
        guard isShown, !isInSidePanel, view.actualHeight > 0 else { return }
        let height = max(0, fitting(drawing.height))
        if panel.height != height { panel.height = height }
        slider.follow(height, in: max(0, fitting(0))...max(0, fitting(.infinity)))
    }

    private func makePanel() {
        for height in [SidebarStyle.pixels(34), SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            panel.rowDefinitions.append(row)
        }
        let header = Grid()
        header.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        tabRow.orientation = .horizontal
        tabRow.spacing = 2
        let scroller = ScrollViewer()
        scroller.content = tabRow
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.verticalScrollMode = .disabled
        scroller.verticalScrollBarVisibility = .disabled
        try? AutomationProperties.setName(tabRow, L10n.string("Terminal"))
        header.children.append(scroller)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 4
        let add = ComposerParts.iconButton("\u{E710}", name: L10n.string("New terminal"), size: 11,
                                           foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
        add.click.addHandler { [weak self] _, _ in self?.addTab() }
        split.click.addHandler { [weak self] _, _ in self?.toggleSplit() }
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            try? ToolTipService.setToolTip(self.hide, WindowsShortcut.toggleTerminal.named(L10n.string("Hide terminal")))
            return true
        }
        hide.click.addHandler { [weak self] _, _ in self?.toggle() }
        for button in [add, split, hide] { buttons.children.append(button) }
        try? Grid.setColumn(buttons, 1)
        header.children.append(buttons)
        panel.children.append(header)

        makeNotice()
        screens.onClose = { [weak self] id in self?.close([id]) }
        try? Grid.setRow(screens.view, 2)
        panel.children.append(screens.view)
        start.content = L10n.string("Start terminal")
        start.horizontalAlignment = .center
        start.verticalAlignment = .center
        start.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.workspace?.terminalStartRequested = true
            self.read()
            self.focus()
        }
        try? Grid.setRow(start, 2)
        panel.children.append(start)
        note.margin = Thickness(left: 12, top: 5, right: 12, bottom: 6)
        note.visibility = .collapsed
        try? Grid.setRow(note, 3)
        panel.children.append(note)
        try? Grid.setRow(panel, 2)
        view.children.append(panel)
    }

    private func makeNotice() {
        SidebarStyle.columns(notice, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        notice.padding = Thickness(left: 12, top: 4, right: 8, bottom: 4)
        notice.background = WindowsTheme.subtleFill.brush
        notice.children.append(noticeText)
        ComposerParts.styleFlat(noticeButton)
        noticeButton.fontSize = 12
        noticeButton.padding = Thickness(left: 8, top: 3, right: 8, bottom: 3)
        noticeButton.click.addHandler { [weak self] _, _ in self?.restartInFolder() }
        try? Grid.setColumn(noticeButton, 1)
        notice.children.append(noticeButton)
        let dismiss = ComposerParts.iconButton("\u{E711}", name: L10n.string("Dismiss"), size: 10,
                                               foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
        dismiss.click.addHandler { [weak self] _, _ in
            guard let self, let target = self.target else { return }
            self.session(self.drawing.shown)?.dismissedFolderNotice = target.folder
        }
        try? Grid.setColumn(dismiss, 2)
        notice.children.append(dismiss)
        try? Grid.setRow(notice, 1)
        panel.children.append(notice)
    }

    private func drawTabs() {
        tabRow.children.clear()
        for tab in drawing.tabs { tabRow.children.append(element(tab)) }
    }

    private func element(_ tab: Drawing.Tab) -> UIElement {
        let row = StackPanel()
        row.orientation = .horizontal
        row.verticalAlignment = .center
        row.cornerRadius = ComposerParts.corners(6)
        let isShown = tab.id == drawing.shown || tab.id == drawing.split
        row.background = isShown ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        let words = StackPanel()
        words.orientation = .horizontal
        words.spacing = 6
        words.children.append(ComposerParts.glyph(Self.glyph, size: 11))
        let title = ComposerParts.label(tab.title, size: 12, color: isShown ? WindowsTheme.text : WindowsTheme.secondaryText)
        title.maxWidth = 180
        words.children.append(title)
        if let status = tab.status {
            let label = ComposerParts.label(status, size: 11.5, color: tab.hasFailed ? ComposerParts.red : WindowsTheme.tertiaryText)
            label.maxWidth = 320
            words.children.append(label)
        }
        let button = Button()
        ComposerParts.styleFlat(button)
        button.height = 26
        button.padding = Thickness(left: 8, top: 0, right: 4, bottom: 0)
        button.content = words
        try? AutomationProperties.setName(button, tab.title)
        try? AutomationProperties.setItemStatus(button, tab.id == drawing.shown ? L10n.string("Selected") : "")
        button.click.addHandler { [weak self] _, _ in self?.choose(tab.id) }
        let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 9,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        close.width = 22
        close.height = 22
        close.click.addHandler { [weak self] _, _ in self?.close([tab.id]) }
        row.children.append(button)
        row.children.append(close)
        row.contextFlyout = menu(tab)
        return row
    }

    private func menu(_ tab: Drawing.Tab) -> MenuFlyout {
        let menu = MenuFlyout()
        let ids = drawing.tabs.map(\.id), index = ids.firstIndex(of: tab.id) ?? 0
        func add(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let entry = TaskActions.item(L10n.string(title), action: action)
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        add("Rename…") { [weak self] in self?.rename(tab.id) }
        add("Restart") { [weak self] in self?.restart(tab.id) }
        menu.items.append(MenuFlyoutSeparator())
        add("Close tab") { [weak self] in self?.close([tab.id]) }
        add("Close Other Tabs", enabled: ids.count > 1) { [weak self] in self?.close(ids.filter { $0 != tab.id }) }
        add("Close Tabs to the Right", enabled: index + 1 < ids.count) { [weak self] in self?.close(Array(ids[(index + 1)...])) }
        return menu
    }

    private func choose(_ id: UUID) {
        guard let session = session(id) else { return }
        workspace?.showTerminalTab(session)
        read()
        focus()
    }

    private func addTab() {
        guard let workspace, let target else { return }
        workspace.openTerminalTab(in: target.folder, launch: .userLoginShell(), taskID: target.taskID)
        log.write("terminal: new tab")
        read()
        focus()
    }

    private func toggleSplit() {
        guard let workspace, let target else { return }
        let unsplits = workspace.splitTerminal != nil
        if unsplits {
            workspace.unsplitTerminal()
        } else {
            workspace.splitTerminal(in: target.folder, launch: .userLoginShell(), taskID: target.taskID)
        }
        read()
        if unsplits { focus() }
    }

    private func close(_ ids: [UUID]) {
        guard let workspace else { return }
        let sessions = workspace.terminals.filter { ids.contains($0.id) }
        guard !sessions.isEmpty else { return }
        let finish: @MainActor () -> Void = { [weak self] in
            let isLast = !workspace.closeTerminalTabs(sessions)
            guard let self else { return }
            self.log.write("terminal: closed \(sessions.count)")
            guard !isLast else { return self.toggle() }
            self.read()
            self.focus()
        }
        guard sessions.contains(where: \.isRunningProgram) else { return finish() }
        ask(TerminalCloseQuestion.title(closing: sessions.count),
            TerminalCloseQuestion.message(closing: sessions, titles: TerminalTabTitle.titles(for: workspace.terminals)),
            confirm: L10n.string(sessions.count > 1 ? "Close terminals" : "Close terminal"), finish)
    }

    private func restart(_ id: UUID) {
        guard let session = session(id) else { return }
        confirmRestart(of: session) { [weak self] in
            self?.workspace?.terminalStartRequested = true
            session.restart()
            self?.choose(id)
        }
    }

    private func restartInFolder() {
        guard let target, let workspace, let session = session(drawing.shown) else { return }
        confirmRestart(of: session) { [weak self] in
            workspace.restartTerminal(in: target.folder, launch: .userLoginShell(), taskID: target.taskID)
            self?.read()
            self?.focus()
        }
    }

    private func confirmRestart(of session: NativeTerminalSession, _ action: @escaping @MainActor () -> Void) {
        guard session.isRunningProgram else { return action() }
        let words = session.foregroundIsUnknown
            ? "Restarting clears the terminal's output and stops any commands that are running."
            : "This stops the terminal's running processes and clears its output."
        ask(L10n.string("Restart terminal?"), L10n.string(words), confirm: L10n.string("Restart terminal"), action)
    }

    private func rename(_ id: UUID) {
        guard let session = session(id) else { return }
        let field = TextBox()
        field.text = session.name ?? ""
        field.placeholderText = TerminalTabTitle.defaultTitle(of: session)
        try? AutomationProperties.setName(field, L10n.string("Rename terminal"))
        ask(L10n.string("Rename terminal"), field, confirm: L10n.string("Rename"), isDefault: true) {
            let name = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
            session.name = name.isEmpty ? nil : name
        }
    }

    private func ask(_ title: String, _ content: Any, confirm: String, isDefault: Bool = false,
                     _ action: @escaping @MainActor () -> Void) {
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = (content as? String).map { ConversationStyle.text($0) } ?? content
        dialog.primaryButtonText = confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = isDefault ? .primary : .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            action()
        }
    }
}
