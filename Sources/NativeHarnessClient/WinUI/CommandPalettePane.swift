import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CommandPalettePane {
    struct Offer {
        var commands: [CommandPaletteItem]
        var tasks: [CommandPaletteItem]
        var notes: @MainActor () -> [CommandPaletteItem] = { [] }
        var settings: @MainActor (String) -> [CommandPaletteItem] = { _ in [] }
    }

    private let look = CommandPaletteLook(isDesign: NewDesign.shows(.palette))
    private let log: QAEventLog
    private let view = Grid()
    private let card = Grid()
    private let field = TextBox()
    private let nothing = StackPanel()
    private let rows: ComposerListRows
    private weak var root: Grid?
    private var offer = Offer(commands: [], tasks: [])
    private var shown: [CommandPaletteItem] = []
    private var notes: [CommandPaletteItem]?
    private var selected: Int?
    private var query = ""
    private var returnFocus: HeldFocus?
    private var returnToPage: (@MainActor () -> Void)?
    private var giveShown: (() -> Void)?

    var isShown: Bool { root != nil }

    init(log: QAEventLog) {
        self.log = log
        rows = ComposerListRows(name: L10n.string("Command palette"), height: look.listMaximumHeight, look: look.rows)
        view.background = (look.isDesign ? ThemeColor(light: .rgba(0, 0, 0, 0.1), dark: .rgba(0, 0, 0, 0.28))
            : ThemeColor(light: .rgba(0, 0, 0, 0.18), dark: .rgba(0, 0, 0, 0.42))).brush
        view.tapped.addHandler { [weak self] _, _ in self?.close() }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let key = ComposerListKey.pressed(args.key, in: .palette), self.take(key) else { return }
            args.handled = true
        }

        let search = Grid()
        search.columnSpacing = look.searchGap
        search.padding = Thickness(left: look.searchSide, top: 0, right: look.searchSide, bottom: 0)
        search.minHeight = look.search
        SidebarStyle.columns(search, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let glass = ConversationStyle.icon("\u{E721}", size: look.searchIcon)
        glass.verticalAlignment = .center
        search.children.append(glass)
        SidebarStyle.styleSearch(field, cornerRadius: 6, fill: WindowsTheme.elevated)
        for state in ["", "PointerOver", "Focused"] {
            _ = field.resources?.insert("TextControlBackground\(state)", ComposerParts.clear)
            _ = field.resources?.insert("TextControlBorderBrush\(state)", ComposerParts.clear)
        }
        field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.fontSize = look.searchText
        field.padding = Thickness(left: 0, top: 5, right: 6, bottom: 6)
        field.placeholderText = L10n.string("Search tasks and commands")
        field.verticalAlignment = .center
        try? AutomationProperties.setName(field, L10n.string("Search tasks and commands"))
        field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        try? Grid.setColumn(field, 1)
        search.children.append(field)
        let end: FrameworkElement = look.isDesign ? Self.escapeKey()
            : ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.close() }
        end.verticalAlignment = .center
        try? Grid.setColumn(end, 2)
        search.children.append(end)

        let words = look.isDesign
            ? ConversationStyle.prose(L10n.string("No matching tasks or commands"), size: Double(DesignTypeMetrics.control),
                                      tone: .secondary, selectable: false)
            : ConversationStyle.prose(L10n.string("No matching tasks or commands"), selectable: false)
        words.horizontalAlignment = .center
        nothing.spacing = 8
        nothing.verticalAlignment = .center
        nothing.visibility = .collapsed
        if !look.isDesign {
            let icon = ConversationStyle.icon("\u{E721}", size: 24)
            icon.horizontalAlignment = .center
            nothing.children.append(icon)
        }
        nothing.children.append(words)

        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            card.rowDefinitions.append(row)
        }
        let shadow = CardShadow(cornerRadius: look.radius, fill: WindowsTheme.elevated, look: look.shadow)
        try? Grid.setRowSpan(shadow.view, 3)
        card.children.append(shadow.view)
        self.shadow = shadow
        let outline = Border()
        outline.background = WindowsTheme.elevated.brush
        outline.borderBrush = WindowsTheme.strongSeparator.brush
        outline.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        outline.cornerRadius = ConversationStyle.corners(look.radius)
        try? Grid.setRowSpan(outline, 3)
        card.children.append(outline)
        card.children.append(search)
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.separator.brush
        try? Grid.setRow(line, 1)
        card.children.append(line)
        rows.view.margin = Thickness(left: look.listInset, top: look.listInset, right: look.listInset, bottom: look.listInset)
        nothing.margin = Thickness(left: 0, top: look.nothing, right: 0, bottom: look.nothing)
        for content in [rows.view, nothing] as [FrameworkElement] {
            try? Grid.setRow(content, 2)
            card.children.append(content)
        }
        card.maxWidth = look.width
        card.maxHeight = look.maximumHeight
        card.margin = Thickness(left: look.side, top: look.above, right: look.side, bottom: 12)
        if look.isDesign { card.verticalAlignment = .top }
        card.tabFocusNavigation = .cycle
        card.tapped.addHandler { _, args in args?.handled = true }
        try? AutomationProperties.setName(card, L10n.string("Command palette"))
        view.children.append(card)
    }

    private var shadow: CardShadow?

    func show(_ offer: Offer, in root: Grid, from focused: Control?, otherwise: @escaping () -> Void) {
        guard !isShown else { return }
        self.offer = offer
        self.root = root
        returnFocus = focused.flatMap { HeldFocus([$0]) }
        returnToPage = focused == nil ? WebPageKeys.returnToPage : nil
        giveShown = otherwise
        try? Grid.setColumnSpan(view, max(1, Int32(root.columnDefinitions.size)))
        try? Grid.setRowSpan(view, max(1, Int32(root.rowDefinitions.size)))
        root.children.append(view)
        WindowKeyboard.cover(root, true)
        field.text = ""
        draw()
        try? view.updateLayout()
        _ = try? field.focus(.programmatic)
        log.write("palette: \(offer.commands.count) commands, \(offer.tasks.count) tasks")
    }

    func close(givesKeyboardBack: Bool = true) {
        guard let root else { return }
        if !givesKeyboardBack {
            returnFocus = nil
            returnToPage = nil
        }
        self.root = nil
        WindowKeyboard.cover(root, false)
        var index: UInt32 = 0
        if root.children.indexOf(view, &index) { root.children.removeAt(index) }
        offer = Offer(commands: [], tasks: [])
        notes = nil
        shown = []
        rows.clear(isShown: false)
        let isBack = returnFocus?.restore() == true || returnToPage != nil || !givesKeyboardBack
        returnFocus = nil
        returnToPage?()
        returnToPage = nil
        if !isBack { giveShown?() }
        giveShown = nil
    }

    private func typed() {
        if field.text != query { draw() }
    }

    private func take(_ key: ComposerListKey) -> Bool {
        typed()
        switch key {
        case .previous: move(by: -1)
        case .next: move(by: 1)
        case .choose:
            guard field.focusState != .unfocused, let selected else { return false }
            run(selected)
        case .dismiss: close()
        case .complete: return false
        }
        return true
    }

    private func move(by offset: Int) {
        selected = CommandPaletteSelection.movedIndex(currentIndex: selected, count: shown.count, offset: offset)
        guard let selected else { return }
        rows.highlight(selected, bringsIntoView: true)
    }

    private func run(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        let item = shown[index]
        log.write("palette ran: \(item.id)")
        close()
        item.action()
    }

    private func draw() {
        guard isShown else { return }
        query = field.text
        if notes == nil, query.hasWords { notes = offer.notes() }
        shown = CommandPaletteSelection.shown(commands: offer.commands, tasks: offer.tasks, notes: notes ?? [],
                                              settings: offer.settings, query: query)
        rows.clear(isShown: !shown.isEmpty)
        nothing.visibility = shown.isEmpty ? .visible : .collapsed
        for (index, item) in shown.enumerated() {
            if let heading = look.heading(of: item, after: index == 0 ? nil : shown[index - 1]) { rows.addHeading(heading) }
            let words = RowWords()
            let mark: @MainActor (Bool) -> Void = { isSelected in words.show(isSelected: isSelected) }
            let look = look
            rows.add(Self.row(item, words, look), name: item.spokenName, detail: item.subtitle, inset: 0,
                     mark: look.isDesign ? mark : nil) { [weak self] in
                self?.run(index)
            }
        }
        selected = shown.isEmpty ? nil : 0
        if let selected { rows.highlight(selected, bringsIntoView: true) }
    }

    private static func escapeKey() -> TextBlock {
        let key = ConversationStyle.text("Esc", size: ConversationStyle.captionSize, tone: .secondary, selectable: false, wraps: false)
        try? AutomationProperties.setAccessibilityView(key, .raw)
        return key
    }

    @MainActor
    private final class RowWords {
        var title: TextBlock?
        var detail: MiddleLabel?

        func show(isSelected: Bool) {
            title?.fontWeight = UWP.FontWeight(weight: isSelected ? 500 : 400)
            detail?.foreground = (isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        }
    }

    private static func icon(_ item: CommandPaletteItem, _ look: CommandPaletteLook) -> FrameworkElement {
        if look.isDesign, !item.isMessage, let logo = item.harness.flatMap({ HarnessIcon.element(for: $0, size: 16) }) { return logo }
        return ConversationStyle.icon(CommandPaletteGlyphs.glyph(item.systemName), size: 13)
    }

    private static func row(_ item: CommandPaletteItem, _ words: RowWords, _ look: CommandPaletteLook) -> UIElement {
        let row = Grid()
        SidebarStyle.least(look.row, of: row)
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.sign(look.rowIcon, size: 13), SidebarStyle.star, SidebarStyle.auto])
        let icon = icon(item, look)
        icon.horizontalAlignment = .center
        icon.verticalAlignment = .center
        row.children.append(icon)
        let title = ConversationStyle.text(item.title, size: 13, selectable: false, wraps: false)
        title.fontWeight = UWP.FontWeight(weight: look.isDesign ? 400 : 500)
        words.title = title
        title.textTrimming = .characterEllipsis
        title.verticalAlignment = .center
        try? ToolTipService.setToolTip(title, item.title)
        try? Grid.setColumn(title, 1)
        row.children.append(title)
        if let shown = look.detail(of: item) {
            let size: Double = look.isDesign ? ConversationStyle.captionSize : 13
            let label = MiddleLabel(shown, size: size, weight: 400, ending: item.isTask || item.isSetting ? .automatic : .words)
            words.detail = label
            let detail = label.view
            detail.maxWidth = 220
            try? Grid.setColumn(detail, 2)
            row.children.append(detail)
        }
        return row
    }
}

@MainActor
enum CommandPaletteGlyphs {
    private static let glyphs: [String: String] = [
        "square.and.pencil": "\u{E70F}", "sidebar.left": "\u{E89F}", "sidebar.right": "\u{E90D}", "archivebox": "\u{E7B8}", "bell": "\u{EA8F}",
        "square.and.arrow.down": "\u{E8B5}", "square.and.arrow.down.on.square": "\u{E8B6}",
        "square.grid.2x2": "\u{E81E}", "gearshape.2": "\u{E713}",
        "doc.text.magnifyingglass": "\u{E8A5}", "bubble.left.and.bubble.right": "\u{E8F2}", "person.2": "\u{E716}",
        "folder": "\u{E8B7}", "doc.text": "\u{E8A5}", "folder.badge.plus": "\u{E8F4}",
        "slider.horizontal.3": "\u{E9E9}", "stop.circle": "\u{E71A}", "play.circle": "\u{E768}",
        "checkmark.circle": "\u{E930}", "circlebadge": "\u{EA3A}", "arrow.uturn.backward": "\u{E7A7}",
        "bubble.left": "\u{E8BD}", "text.bubble": "\u{E8BD}", "desktopcomputer": "\u{E7F4}", "calendar": "\u{E787}",
        "list.bullet.rectangle": "\u{E8FD}", "rectangle.righthalf.inset.filled": "\u{E90D}",
        "rectangle.bottomhalf.inset.filled": "\u{E90E}", "rectangle.badge.xmark": "\u{E711}",
        "macwindow.badge.plus": "\u{E78B}",
        "arrow.down.right.and.arrow.up.left": "\u{E73F}", "arrow.up.left.and.arrow.down.right": "\u{E740}",
        "arrow.left": "\u{E72B}", "arrow.right": "\u{E72A}", "arrow.up": "\u{E74A}", "arrow.down": "\u{E74B}",
        "rectangle.split.2x1": "\u{E89F}", "pencil": "\u{E70F}", "questionmark.circle": "\u{E897}",
        "plus.magnifyingglass": "\u{E8A3}", "minus.magnifyingglass": "\u{E71F}", "1.magnifyingglass": "\u{E9A6}",
        "pin": "\u{E718}", "pin.slash": "\u{E77A}", "arrow.triangle.branch": ConversationStyle.Glyph.branch, "cpu": "\u{E950}",
        "exclamationmark.bubble": ConversationStyle.Glyph.report
    ]

    static func glyph(_ systemName: String) -> String {
        glyphs[systemName] ?? SettingsSection.allCases.first { $0.systemName == systemName }.map(SettingsStyle.glyph) ?? "\u{E756}"
    }
}
