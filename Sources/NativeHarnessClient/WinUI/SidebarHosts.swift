import Foundation
import UWP
import WinUI

@MainActor
enum SidebarHostStyle {
    static var markWidth: Double { TextScale.shared.value.room(16, holding: 11) }
    static let markLeading = SidebarStyle.labelLeading - SidebarStyle.rowInset - 2
    static var titleLeading: Double { markLeading + markWidth + 6 }
    static let subtitledHeight: Double = 36
    static let gap: Double = 12
    private static let connected = ThemeColor(light: UWP.Color(a: 255, r: 0x28, g: 0xCD, b: 0x41),
                                              dark: UWP.Color(a: 255, r: 0x32, g: 0xD7, b: 0x4B), design: \.ok)
    private static let reconnecting = ThemeColor(light: UWP.Color(a: 255, r: 0xFF, g: 0x95, b: 0x00),
                                                 dark: UWP.Color(a: 255, r: 0xFF, g: 0x9F, b: 0x0A), design: \.warn)

    static func color(_ connection: DesktopHostConnectionState) -> ThemeColor {
        switch connection {
        case .connected: connected
        case .reconnecting: reconnecting
        case .offline: WindowsTheme.tertiaryText
        }
    }

    static func connectionName(_ connection: DesktopHostConnectionState) -> String {
        switch connection {
        case .connected: L10n.string("Connected")
        case .reconnecting: L10n.string("Reconnecting…")
        case .offline: L10n.string("Offline")
        }
    }

    static func glyph(_ host: DesktopHostID, os: DesktopHostOS) -> String {
        if host == .local { return "\u{E977}" }
        return switch os {
        case .windows: "\u{E977}"
        case .linux: "\u{E756}"
        case .mac, .unknown: "\u{E7F4}"
        }
    }

    static func unavailable(_ reason: MultiHostSidebarProjection.HostChoice.Unavailable) -> String {
        switch reason {
        case .offline: L10n.string("Offline")
        case .reconnecting: L10n.string("Reconnecting…")
        case .cannotStartTasks: L10n.string("No coding agent found")
        }
    }

    static func dot(_ connection: DesktopHostConnectionState) -> Ellipse {
        let dot = Ellipse()
        dot.width = SidebarStyle.statusDotSize
        dot.height = SidebarStyle.statusDotSize
        dot.fill = color(connection).brush
        dot.verticalAlignment = .center
        return dot
    }
}

struct SidebarHostEvents {
    var newTask: @MainActor (DesktopHostID) -> Void = { _ in }
    var newTaskInProject: @MainActor (String, URL) -> Void = { _, _ in }
    var openWindow: @MainActor (String) -> Void = { _ in }
    var openSettings: @MainActor (String) -> Void = { _ in }
    var openArchived: @MainActor (String) -> Void = { _ in }
    var remove: @MainActor (String) -> Void = { _ in }
    var settings: @MainActor () -> Void = {}
    var connectAnother: @MainActor () -> Void = {}
}

@MainActor
struct SidebarHostSource {
    let directory: RemoteHostDirectory
    let localName: String
    let actions: @MainActor (String) -> TaskActions?
}

@MainActor
final class SidebarHostHeader {
    struct State: Equatable {
        var host: DesktopHostID
        var title: String
        var subtitle: String?
        var os: DesktopHostOS
        var connection: DesktopHostConnectionState?
        var unread = 0
        var attention = 0
        var isCollapsed: Bool
        var offersNewTask: Bool
        var autoConnect = true
    }

    let view = StackPanel()
    var onToggle: () -> Void = {}
    var onNewTask: () -> Void = {}
    var onReconnect: () -> Void = {}
    var fillMenu: (MenuFlyout, State) -> Void = { _, _ in }
    var isFirst = false {
        didSet { if isFirst != oldValue { spaceAbove() } }
    }
    private(set) var drawn: State?
    private var isHovering = false
    private let row = Grid()
    let header = Button()
    private let mark = Border()
    private let name = SidebarStyle.label("", semibold: true)
    private let dot = Border()
    private let subtitle = SidebarStyle.label("", size: 11, color: WindowsTheme.tertiaryText)
    private let caret = SidebarStyle.glyph("\u{E76C}", size: 8, color: WindowsTheme.secondaryText)
    private let counts = TextBlock()
    private let hoverButtons = StackPanel()
    private let newTask = Button()
    private let options = Button()
    private let menu = MenuFlyout()
    let offline = Button()

    init() {
        let words = Grid()
        SidebarStyle.columns(words, [SidebarStyle.pixels(SidebarHostStyle.titleLeading), SidebarStyle.star, SidebarStyle.auto])
        mark.width = SidebarHostStyle.markWidth
        mark.horizontalAlignment = .left
        mark.verticalAlignment = .center
        mark.margin = Thickness(left: SidebarHostStyle.markLeading, top: 0, right: 0, bottom: 0)
        words.children.append(mark)
        let lines = StackPanel()
        lines.verticalAlignment = .center
        let top = Grid()
        top.horizontalAlignment = .left
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        top.children.append(name)
        dot.verticalAlignment = .center
        dot.margin = Thickness(left: 5, top: 0, right: 0, bottom: 0)
        try? Grid.setColumn(dot, 1)
        top.children.append(dot)
        caret.margin = Thickness(left: 5, top: 1, right: 0, bottom: 0)
        caret.verticalAlignment = .center
        try? Grid.setColumn(caret, 2)
        top.children.append(caret)
        lines.children.append(top)
        subtitle.visibility = .collapsed
        lines.children.append(subtitle)
        try? Grid.setColumn(lines, 1)
        words.children.append(lines)
        counts.fontSize = 11
        ConversationStyle.steadyDigits(counts)
        counts.verticalAlignment = .center
        counts.margin = Thickness(left: 4, top: 0, right: 2, bottom: 0)
        try? Grid.setColumn(counts, 2)
        words.children.append(counts)

        SidebarStyle.stylePlain(header)
        header.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        header.content = words
        try? AutomationProperties.setHeadingLevel(header, .level2)
        header.click.addHandler { [weak self] _, _ in self?.onToggle() }
        spaceAbove()
        row.children.append(header)

        hoverButtons.orientation = .horizontal
        hoverButtons.horizontalAlignment = .right
        hoverButtons.verticalAlignment = .center
        hoverButtons.margin = Thickness(left: 0, top: 0, right: 3, bottom: 0)
        hoverButtons.opacity = 0
        newTask.click.addHandler { [weak self] _, _ in self?.onNewTask() }
        for (button, glyph) in [(options, "\u{E712}"), (newTask, "\u{E710}")] {
            SidebarStyle.stylePlain(button)
            SidebarStyle.leastSquare(24, of: button)
            button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            button.cornerRadius = CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
            button.isTabStop = false
            let symbol = SidebarStyle.glyph(glyph, size: glyph == "\u{E710}" ? 10 : 11, color: WindowsTheme.secondaryText)
            symbol.horizontalAlignment = .center
            button.content = symbol
            hoverButtons.children.append(button)
        }
        menu.opening.addHandler { [weak self] _, _ in
            guard let self, let state = self.drawn else { return }
            self.menu.items.clear()
            self.fillMenu(self.menu, state)
            DesignMenus.dress(self.menu, of: .sidebarRows)
        }
        options.flyout = menu
        header.contextFlyout = menu
        row.children.append(hoverButtons)
        row.pointerEntered.addHandler { [weak self] _, _ in self?.showHoverButtons(true) }
        row.pointerExited.addHandler { [weak self] _, _ in self?.showHoverButtons(false) }
        view.children.append(row)

        SidebarStyle.stylePlain(offline)
        offline.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        offline.padding = Thickness(left: SidebarStyle.gutterWidth, top: 0, right: 8, bottom: 0)
        SidebarStyle.least(SidebarStyle.secondaryLineHeight, of: offline)
        let line = TextBlock()
        line.fontSize = SidebarStyle.titleFontSize
        line.verticalAlignment = .center
        for (words, color) in [(L10n.string("Offline"), WindowsTheme.secondaryText), (" · ", WindowsTheme.tertiaryText),
                               (L10n.string("Reconnect"), WindowsTheme.accentText)] {
            let run = Run()
            run.text = words
            run.foreground = color.brush
            line.inlines.append(run)
        }
        offline.content = line
        offline.click.addHandler { [weak self] _, _ in self?.onReconnect() }
        offline.visibility = .collapsed
        view.children.append(offline)
    }

    private func spaceAbove() {
        row.margin = Thickness(left: SidebarStyle.rowInset, top: isFirst ? SidebarStyle.sectionGap : SidebarHostStyle.gap,
                               right: SidebarStyle.rowInset, bottom: 0)
    }

    private func showHoverButtons(_ shown: Bool) {
        isHovering = shown
        hoverButtons.opacity = shown ? 1 : 0
        counts.visibility = shown ? .collapsed : .visible
        header.padding.right = shown ? SidebarStyle.hoverButtonsRoom : SidebarStyle.rowTrailingPadding
        name.foreground = (shown ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        drawCaret()
    }

    private func drawCaret() {
        SidebarStyle.showCaret(caret, isCollapsed: drawn?.isCollapsed == true, isHovering: isHovering)
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        let before = drawn
        drawn = state
        if before?.os != state.os || before?.host != state.host {
            let glyph = SidebarStyle.glyph(SidebarHostStyle.glyph(state.host, os: state.os), size: 11,
                                           color: WindowsTheme.secondaryText)
            glyph.horizontalAlignment = .center
            glyph.verticalAlignment = .center
            mark.child = glyph
        }
        name.text = state.title
        subtitle.text = state.subtitle ?? ""
        subtitle.visibility = state.subtitle == nil ? .collapsed : .visible
        dot.child = state.connection.map { SidebarHostStyle.dot($0) }
        dot.visibility = state.connection == nil ? .collapsed : .visible
        SidebarStyle.least(state.subtitle == nil ? SidebarStyle.headerHeight : SidebarHostStyle.subtitledHeight, of: header)
        drawCaret()
        let needsAttention = state.attention > 0
        let count = state.connection == .connected ? (needsAttention ? state.attention : state.unread) : 0
        counts.text = count > 0 ? "\(count)" : ""
        counts.fontWeight = UWP.FontWeight(weight: needsAttention ? 600 : 400)
        counts.foreground = (needsAttention ? SidebarStyle.orange : WindowsTheme.secondaryText).brush
        newTask.visibility = state.offersNewTask ? .visible : .collapsed
        options.visibility = state.host == .local ? .collapsed : .visible
        offline.visibility = state.connection == .offline && !state.isCollapsed ? .visible : .collapsed

        var spoken = [state.title] + (state.subtitle.map { [$0] } ?? [])
        if state.subtitle == nil, let connection = state.connection {
            spoken.append(SidebarHostStyle.connectionName(connection))
        }
        if state.attention > 0 { spoken.append(L10n.format("%lld need attention", state.attention)) }
        if state.unread > 0 { spoken.append(L10n.format("%lld unread", state.unread)) }
        let label = spoken.joined(separator: ", ")
        try? AutomationProperties.setName(header, label)
        try? AutomationProperties.setItemStatus(header, L10n.string(state.isCollapsed ? "Collapsed" : "Expanded"))
        try? ToolTipService.setToolTip(header, ([label, L10n.string(state.isCollapsed ? "Show this computer's tasks" : "Hide this computer's tasks")])
            .joined(separator: "\n"))
        let newTaskName = L10n.format("New task on %@", state.title)
        try? AutomationProperties.setName(newTask, newTaskName)
        try? ToolTipService.setToolTip(newTask, newTaskName)
        let optionsName = L10n.format("%@ options", state.title)
        try? AutomationProperties.setName(options, optionsName)
        try? ToolTipService.setToolTip(options, optionsName)
        let reconnectName = L10n.format("Reconnect to %@", state.title)
        try? AutomationProperties.setName(offline, reconnectName)
    }
}

@MainActor
final class SidebarHostSection {
    let id: String
    let view = StackPanel()
    let header = SidebarHostHeader()
    let body: SidebarTaskBody
    let hasActions: Bool
    private let empty = SidebarStyle.label("", size: SidebarStyle.titleFontSize)

    init(id: String, actions: TaskActions?, disclosure: SidebarDisclosureStore) {
        self.id = id
        hasActions = actions != nil
        body = SidebarTaskBody(actions: actions, disclosure: disclosure, managesProjects: false,
                               isUnderHost: true)
        view.children.append(header.view)
        view.children.append(body.view)
        empty.margin = Thickness(left: SidebarStyle.rowInset + SidebarStyle.gutterWidth, top: 6, right: 8, bottom: 6)
        view.children.append(empty)
    }

    var visibleLists: [SidebarList] { body.view.visibility == .visible ? body.visibleLists : [] }

    func show(_ state: SidebarHostHeader.State, body drawing: SidebarTaskBody.Drawing, isSearching: Bool) {
        header.show(state)
        body.view.visibility = state.isCollapsed && !isSearching ? .collapsed : .visible
        body.view.opacity = state.connection == .offline ? 0.55 : 1
        let hasRows = drawing.layout.chats != nil || !drawing.layout.sections.isEmpty || !drawing.layout.states.isEmpty
        empty.text = L10n.string(isSearching ? "No matching tasks." : "No tasks yet")
        empty.visibility = state.isCollapsed || hasRows ? .collapsed : .visible
        empty.opacity = body.view.opacity
        body.offersNewTask = state.offersNewTask
        body.draw(drawing, filtering: isSearching)
    }
}
