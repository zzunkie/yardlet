import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum SettingsStyle {
    static let look = SettingsLook.shown
    static var listWidth: Double { TextScale.shared.value.width(look.list, holding: 13, atMost: 320) + look.listOutside }
    static let listInset = look.listInset
    static let listRowInset = look.rowInset
    static let listRowHeight = look.row
    static let listRowSpacing: Double = 2
    static let rowCornerRadius = look.rowRadius
    static let iconSize: Double = 13
    static let iconWidth = look.iconWidth
    static let iconSpacing = look.iconGap
    static let accountRowHeight: Double = 46
    static let accountRowInset = look.accountInset
    static let accountMarkSize = look.accountMark
    static let accountMarkWidth = look.accountMarkWidth
    static let controlFontSize: Double = 13
    static let detailFontSize: Double = 12
    static let titleFontSize: Double = 18
    static let titleHeight: Double = 24
    static let headerSpacing: Double = 16
    static let controlSpacing = look.controlGap
    static let groupSpacing = look.groupGap
    static let groupTitleSpacing: Double = 8
    static let groupRadius = look.groupRadius
    static let titleLeading = look.titleLeading
    static let pageInset = look.pageInset
    static let searchHeight = look.search
    static let headControlHeight = look.headControl
    static let searchCornerRadius = look.searchRadius
    static let headSearchRadius = look.headSearchRadius

    static func glyph(_ section: SettingsSection) -> String {
        switch section {
        case .yardletAccount: "\u{EA8C}"
        case .appearance: "\u{E793}"
        case .keyboardShortcuts: "\u{E765}"
        case .notifications: "\u{EA8F}"
        case .accounts: "\u{E716}"
        case .harnesses: "\u{E81E}"
        case .cliUpdates: "\u{E895}"
        case .usage: "\u{E9D2}"
        case .connectors: "\u{E71B}"
        case .browser: "\u{E774}"
        case .instructions: "\u{E8E4}"
        case .remote: "\u{E703}"
        case .vault: "\u{E8D7}"
        default: "\u{E713}"
        }
    }
}

@MainActor
final class SettingsNavigation {
    let view = Border()
    var onOpen: (SettingsDestination) -> Void = { _ in }
    private var sections: [SettingsSection]
    private let items: @MainActor () -> [SettingsSearchItem]
    private let search = TextBox()
    private let scroller = ScrollViewer()
    private let sectionPanel = StackPanel()
    private let resultPanel = StackPanel()
    private let accountWords = SidebarStyle.label("", size: SettingsStyle.detailFontSize)
    private let noResults = SettingsGroup.text(L10n.string("No matching settings"))
    private let results = SidebarList()
    private var lists: [SidebarList] = []
    private var rows: [SettingsSection: ListViewItem] = [:]
    private var section: SettingsSection
    private var query = ""
    private var searched: [SettingsSearchItem] = []
    private var found: [SettingsSearchItem] = []
    private var resultRows: [String: ListViewItem] = [:]
    private var opened: String?
    private let head = Border()
    private var searchRow = Grid()
    var isAbovePage = false {
        didSet {
            guard isAbovePage != oldValue else { return }
            head.visibility = isAbovePage ? .collapsed : .visible
            guard !SettingsStyle.look.isDesign else { return placePlate() }
            view.borderThickness = Thickness(left: 0, top: 0, right: isAbovePage ? 0 : 1, bottom: isAbovePage ? 1 : 0)
        }
    }

    init(sections: [SettingsSection], section: SettingsSection, items: @escaping @MainActor () -> [SettingsSearchItem]) {
        self.sections = sections
        self.section = section
        self.items = items
        view.background = WindowsTheme.innerRail.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 1, bottom: 0)
        let column = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            column.rowDefinitions.append(row)
        }
        let heading = SidebarStyle.label(L10n.string("Settings"), size: SettingsStyle.controlFontSize,
                                         color: WindowsTheme.text, semibold: true)
        head.minHeight = SettingsStyle.look.listHead
        head.margin = Thickness(left: SettingsStyle.listInset + SettingsStyle.listRowInset, top: SettingsStyle.pageInset,
                                right: SettingsStyle.listInset, bottom: 0)
        head.child = heading
        if SettingsStyle.look.isDesign { dressPlate() }
        column.children.append(head)
        let field = makeSearch()
        searchRow = field
        if SettingsStyle.look.isDesign { placePlate() }
        try? Grid.setRow(field, 1)
        column.children.append(field)

        sectionPanel.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .down: self.moveSection(by: 1)
            case .up: self.moveSection(by: -1)
            case .home, .pageUp: self.openSection(self.lists.first?.keys.first)
            case .end, .pageDown: self.openSection(self.lists.last?.keys.last)
            default: return
            }
            args.handled = true
            _ = try? self.rows[self.section]?.focus(.keyboard)
        }
        makeSections()
        makeResults()
        let content = StackPanel()
        content.children.append(sectionPanel)
        content.children.append(resultPanel)
        scroller.content = content
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setRow(scroller, 2)
        column.children.append(scroller)
        view.child = column
    }

    private func dressPlate() {
        view.borderBrush = WindowsTheme.quietEdge.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(SettingsStyle.look.listRadius)
        view.backgroundSizing = .outerBorderEdge
        head.margin.top = 0
        scroller.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
    }

    private func placePlate() {
        let outside = SettingsStyle.look.listOutside
        view.margin = Thickness(left: outside, top: outside, right: isAbovePage ? outside : 0, bottom: isAbovePage ? 0 : outside)
        searchRow.margin.top = isAbovePage ? SettingsStyle.listInset : 0
    }

    func choose(_ section: SettingsSection) {
        self.section = section
        for list in lists { list.choose(list.keys.contains(section.rawValue) ? section.rawValue : nil) }
    }

    func offer(_ sections: [SettingsSection]) {
        guard sections != self.sections else { return }
        self.sections = sections
        let hasKeyboard = rows.values.contains { $0.focusState != .unfocused }
        sectionPanel.children.clear()
        lists = []
        rows = [:]
        makeSections()
        choose(section)
        if hasKeyboard { focusSection() }
    }

    func showAccount(_ words: String) {
        accountWords.text = words
        if let row = rows[.yardletAccount] { try? AutomationProperties.setItemStatus(row, words) }
    }

    func focusSection() {
        guard let row = rows[section] else { return focusSearch() }
        try? row.updateLayout()
        WindowKeyboard.give(to: row)
    }

    func focusSearch() {
        try? view.updateLayout()
        _ = try? search.focus(.programmatic)
        try? search.selectAll()
    }

    private func makeSearch() -> Grid {
        let row = SearchRow.style(search, words: L10n.string("Search"), height: SettingsStyle.searchHeight,
                                  cornerRadius: SettingsStyle.searchCornerRadius)
        row.margin = Thickness(left: SettingsStyle.listInset, top: SettingsStyle.listInset,
                               right: SettingsStyle.listInset, bottom: 0)
        try? AutomationProperties.setName(search, L10n.string("Search settings"))
        search.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        search.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            self.typed()
            switch args.key {
            case .down: self.query.isEmpty ? self.moveSection(by: 1) : self.moveResult(by: 1)
            case .up: self.query.isEmpty ? self.moveSection(by: -1) : self.moveResult(by: -1)
            case .enter:
                guard let item = self.found.first(where: { $0.id == self.opened }) ?? self.found.first else { return }
                self.open(item)
            case .escape:
                guard !self.search.text.isEmpty else { return }
                self.search.text = ""
            default: return
            }
            args.handled = true
        }
        return row
    }

    private func makeSections() {
        sectionPanel.padding = Thickness(left: 0, top: SettingsStyle.listInset, right: 0, bottom: SettingsStyle.listInset)
        if sections.contains(.yardletAccount) { list([.yardletAccount], named: SettingsSection.yardletAccount.title) }
        for group in SettingsSection.Group.allCases {
            let members = sections.filter { $0.group == group }
            guard !members.isEmpty else { continue }
            let title = SidebarStyle.label(group.title, size: SettingsStyle.detailFontSize, semibold: true)
            title.margin = Thickness(left: SettingsStyle.listInset + SettingsStyle.listRowInset, top: 12,
                                     right: SettingsStyle.listInset, bottom: 6)
            try? AutomationProperties.setHeadingLevel(title, .level2)
            sectionPanel.children.append(title)
            list(members, named: group.title)
        }
    }

    private func list(_ members: [SettingsSection], named name: String) {
        let list = SidebarList()
        try? AutomationProperties.setName(list.view, name)
        list.fill(members.map { member in
            let item = member == .yardletAccount ? accountRow() : Self.sectionRow(member)
            rows[member] = item.view
            return (key: member.rawValue, item: item)
        })
        list.onPick = { [weak self] key in
            guard let picked = SettingsSection(rawValue: key) else { return }
            self?.onOpen(SettingsDestination(picked))
        }
        lists.append(list)
        sectionPanel.children.append(list.view)
    }

    private func accountRow() -> SidebarItem {
        let section = SettingsSection.yardletAccount
        let grid = Grid()
        SidebarStyle.least(SettingsStyle.accountRowHeight, of: grid)
        SidebarStyle.columns(grid, [
            SidebarStyle.pixels(SettingsStyle.accountRowInset + SettingsStyle.accountMarkWidth + SettingsStyle.iconSpacing),
            SidebarStyle.star])
        let item = ListViewItem()
        let plate = SidebarList.shape(item, around: grid, cornerRadius: SettingsStyle.rowCornerRadius, isOutlined: false)
        item.margin = Thickness(left: SettingsStyle.listInset, top: 0, right: SettingsStyle.listInset,
                                bottom: SettingsStyle.listRowSpacing)
        let mark = Border(), size = SettingsStyle.accountMarkSize
        mark.width = size
        mark.height = size
        mark.cornerRadius = ConversationStyle.corners(size / 2)
        mark.background = WindowsTheme.secondaryText.brush
        mark.margin = Thickness(left: SettingsStyle.accountRowInset + (SettingsStyle.accountMarkWidth - size) / 2,
                                top: 0, right: 0, bottom: 0)
        mark.horizontalAlignment = .left
        mark.verticalAlignment = .center
        let person = SidebarStyle.glyph(SettingsStyle.glyph(section), size: size / 2, color: WindowsTheme.innerRail)
        person.horizontalAlignment = .center
        person.verticalAlignment = .center
        mark.child = person
        grid.children.append(mark)
        let title = SidebarStyle.label(section.title, size: SettingsStyle.controlFontSize, color: WindowsTheme.text)
        title.fontWeight = UWP.FontWeight(weight: 500)
        (accountWords.parent as? StackPanel)?.children.clear()
        let words = StackPanel()
        words.spacing = SettingsStyle.look.accountGap
        words.verticalAlignment = .center
        words.children.append(title)
        words.children.append(accountWords)
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        item.content = grid
        try? AutomationProperties.setName(item, section.title)
        try? AutomationProperties.setItemStatus(item, accountWords.text)
        return SidebarItem(view: item, plate: plate)
    }

    private func makeResults() {
        resultPanel.padding = Thickness(left: 0, top: SettingsStyle.listInset, right: 0, bottom: SettingsStyle.listInset)
        resultPanel.visibility = .collapsed
        noResults.margin = Thickness(left: SettingsStyle.listInset + SettingsStyle.listRowInset, top: 8,
                                     right: SettingsStyle.listInset, bottom: 0)
        resultPanel.children.append(noResults)
        try? AutomationProperties.setName(results.view, L10n.string("Search results"))
        results.onPick = { [weak self] key in
            guard let self, let item = self.found.first(where: { $0.id == key }) else { return }
            self.open(item)
        }
        resultPanel.children.append(results.view)
    }

    private func typed() {
        let words = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if words != query { look(for: words) }
    }

    private func look(for words: String) {
        if query.isEmpty { searched = items() }
        query = words
        opened = nil
        found = SettingsSearch.listed(words, in: searched)
        results.empty()
        let shown = found.map { (key: $0.id, item: Self.resultRow($0)) }
        resultRows = Dictionary(shown.map { ($0.key, $0.item.view) }, uniquingKeysWith: { first, _ in first })
        results.fill(shown)
        noResults.visibility = found.isEmpty ? .visible : .collapsed
        sectionPanel.visibility = words.isEmpty ? .visible : .collapsed
        resultPanel.visibility = words.isEmpty ? .collapsed : .visible
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func moveSection(by offset: Int) {
        guard let id = SettingsSectionNavigationProjection.targetSectionID(
            in: lists.flatMap(\.keys), focusedID: section.rawValue, offset: offset) else { return }
        openSection(id)
    }

    private func openSection(_ id: String?) {
        guard let next = id.flatMap(SettingsSection.init(rawValue:)), next != section else { return }
        onOpen(SettingsDestination(next))
    }

    private func moveResult(by offset: Int) {
        guard !found.isEmpty else { return }
        let current = opened.flatMap { id in found.firstIndex { $0.id == id } }
        open(found[current.map { min(max($0 + offset, 0), found.count - 1) } ?? (offset > 0 ? 0 : found.count - 1)])
    }

    private func open(_ item: SettingsSearchItem) {
        opened = item.id
        results.choose(item.id)
        try? resultRows[item.id]?.startBringIntoView()
        onOpen(item.destination)
    }

    private static func sectionRow(_ section: SettingsSection) -> SidebarItem {
        let title = SidebarStyle.label(section.title, size: SettingsStyle.controlFontSize, color: WindowsTheme.text)
        let row = row(section: section, title: title, content: title)
        try? AutomationProperties.setName(row.view, section.title)
        return row
    }

    private static func resultRow(_ item: SettingsSearchItem) -> SidebarItem {
        let words = StackPanel()
        words.spacing = 2
        let room = SettingsStyle.look.resultPadding
        words.margin = Thickness(left: 0, top: room, right: 0, bottom: room)
        words.verticalAlignment = .center
        let title = SidebarStyle.label(item.title, size: SettingsStyle.controlFontSize, color: WindowsTheme.text)
        WholeWords.wrap(title, lines: 2)
        words.children.append(title)
        if item.kind != .section {
            words.children.append(SidebarStyle.label(item.section.title, size: SettingsStyle.detailFontSize))
        }
        let row = row(section: item.section, title: title, content: words, isTall: item.kind != .section)
        try? AutomationProperties.setName(row.view, item.kind == .section ? item.title : "\(item.title), \(item.section.title)")
        return row
    }

    private static func row(section: SettingsSection, title: TextBlock, content: FrameworkElement,
                            isTall: Bool = false) -> SidebarItem {
        let grid = Grid()
        grid.minHeight = SettingsStyle.listRowHeight
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star])
        let item = ListViewItem()
        let plate = SidebarList.shape(item, around: grid, cornerRadius: SettingsStyle.rowCornerRadius, isOutlined: false)
        item.margin = Thickness(left: SettingsStyle.listInset, top: 0, right: SettingsStyle.listInset,
                                bottom: SettingsStyle.listRowSpacing)
        let isDesign = SettingsStyle.look.isDesign
        let mark = SidebarStyle.glyph(SettingsStyle.glyph(section), size: SettingsStyle.iconSize,
                                      color: isDesign ? WindowsTheme.accentText : WindowsTheme.secondaryText)
        mark.minWidth = SettingsStyle.iconWidth
        mark.margin = Thickness(left: SettingsStyle.listRowInset, top: isTall ? SettingsStyle.look.resultPadding + 2 : 0,
                                right: SettingsStyle.iconSpacing, bottom: 0)
        mark.horizontalAlignment = .left
        mark.verticalAlignment = isTall ? .top : .center
        grid.children.append(mark)
        try? Grid.setColumn(content, 1)
        grid.children.append(content)
        plate.onChosen = { isChosen in
            if !isDesign { mark.foreground = (isChosen ? WindowsTheme.text : WindowsTheme.secondaryText).brush }
            title.fontWeight = UWP.FontWeight(weight: isChosen ? 500 : 400)
        }
        item.content = grid
        return SidebarItem(view: item, plate: plate)
    }
}

@MainActor
enum WindowsSettingsSearch {
    static let appVersion = "app_version"
    static let connectToMac = "connect_to_mac"
    static let windowsNotifications = "windows_notifications"
    static let externalAgents = "external_agents_windows"
    static let notesFolder = "notes_folder"

    static let pageItems = SettingsSearch.pageItems + [
        .pageItem(notesFolder, in: .general, title: "Notes folder"),
        .pageItem(appVersion, in: .general, title: "Check for Updates", keywords: YardletSetting.checkForUpdates.keywords),
        .pageItem(connectToMac, in: .remote, title: "Connect to another computer",
                  keywords: "another computer, connection link, paired computers"),
        .pageItem(windowsNotifications, in: .notifications, title: "Windows notifications",
                  keywords: "allow notifications, notification permission, Windows Settings"),
        .pageItem(externalAgents, in: .connectors, title: "Let agents on this PC use Yardlet",
                  keywords: "external agents, MCP bridge, Claude Desktop, Hermes, OpenClaw, local agent")
    ]

    static func items(sections: [SettingsSection], places: Set<String>, context: YardletSettingsContext) -> [SettingsSearchItem] {
        let settings = YardletSettingCatalog.all.compactMap { setting -> (setting: YardletSetting, target: YardletSetting)? in
            guard places.contains(setting.id), let target = setting.target(in: context),
                  places.contains(target.id) else { return nil }
            return (setting, target)
        }
        return SettingsSearch.items(sections: sections, settings: settings, pageItems: pageItems.filter {
            $0.destination.anchor.map(places.contains) ?? true
        })
    }
}

@MainActor
final class SettingsHighlight {
    let layer = Grid()
    private static let strength: Double = 0.14
    private static let holdSeconds = 1.6
    private static let fadeSeconds = 0.4
    private static let overhang: Double = 8
    private let mark = Border()
    private let settings = UWP.UISettings()
    private var ending: Task<Void, Never>?

    init() {
        layer.isHitTestVisible = false
        let fill = Border()
        fill.background = WindowsTheme.accent.brush
        fill.opacity = Self.strength
        fill.cornerRadius = ConversationStyle.corners(SettingsStyle.rowCornerRadius)
        mark.child = fill
        mark.horizontalAlignment = .left
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        layer.children.append(mark)
    }

    func hide() {
        ending?.cancel()
        mark.visibility = .collapsed
    }

    func show(_ element: FrameworkElement, in scroller: ScrollViewer?) {
        hide()
        guard element.actualHeight > 0, let transform = try? element.transformToVisual(layer),
              let bounds = try? transform.transformBounds(Rect(x: 0, y: 0, width: Float(element.actualWidth),
                                                               height: Float(element.actualHeight))) else { return }
        let moves = settings.animationsEnabled
        let top = Double(bounds.y), height = Double(bounds.height)
        if let scroller {
            _ = try? scroller.changeView(nil, max(0, top - max(0, scroller.viewportHeight - height) / 2), nil, !moves)
        }
        mark.margin = Thickness(left: Double(bounds.x) - Self.overhang, top: top, right: 0, bottom: 0)
        mark.width = Double(bounds.width) + 2 * Self.overhang
        mark.height = height
        mark.visibility = .visible
        if moves { fade() }
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.holdSeconds + Self.fadeSeconds))
            guard !Task.isCancelled else { return }
            self?.mark.visibility = .collapsed
        }
    }

    private func fade() {
        guard let visual = try? ElementCompositionPreview.getElementVisual(mark), let compositor = visual.compositor,
              let fading = try? compositor.createScalarKeyFrameAnimation() else { return }
        let whole = Self.holdSeconds + Self.fadeSeconds
        try? fading.insertKeyFrame(0, 1)
        try? fading.insertKeyFrame(Float(Self.holdSeconds / whole), 1)
        try? fading.insertKeyFrame(1, 0)
        fading.duration = WindowsFoundation.TimeSpan(duration: Int64(whole * 10_000_000))
        try? visual.startAnimation("Opacity", fading)
    }
}
