import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
enum SidebarStyle {
    static var rowHeight: Double { NewDesign.shows(.sidebarRows) ? Double(DesignMetrics.line) : choiceHeight }
    static var twoLineRowHeight: Double { NewDesign.shows(.sidebarRows) ? Double(DesignMetrics.twoLine) : 42 }
    static let choiceHeight: Double = 30
    static let homeRowHeight: Double = 28
    static let rowCornerRadius: Double = 10
    static let sectionGap: Double = 16
    static let rowInset: Double = 4
    static let rowSpacing: Double = 1
    static let gutterWidth: Double = 32
    static let familyIndent: Double = 20
    static let familyGuideLength: Double = 10
    static let familyGuideRadius: Double = 6
    static let familyGuide = ThemeColor(light: .ink(0.22), dark: .paper(0.22), design: \.edge)
    static let secondaryLineHeight: Double = 28
    static let rowTrailingPadding: Double = 8
    static let hoverButtonsRoom: Double = 58
    static let titleFontSize: Double = 13
    static let labelLeading: Double = 13
    static let labelFontSize: Double = 12
    static var sectionFontSize: Double { NewDesign.shows(.sidebarRows) ? Double(DesignTypeMetrics.caption) : 10 }
    static let headerHeight: Double = 28
    static let outlineThickness: Double = 0.5
    static let statusDotSize: Double = 6

    static let green = ThemeColor(light: .rgb(0.157, 0.804, 0.255), dark: .rgb(0.196, 0.843, 0.294), design: \.ok)
    static let orange = ComposerParts.orange
    static let red = ThemeColor(light: .rgb(1.00, 0.23, 0.19), dark: .rgb(1.00, 0.27, 0.23), design: \.bad)
    static let clear = SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))

    static func styleRows(of list: ListView) {
        let resources = list.resources
        func set(_ key: String, _ value: Any) { _ = resources?.insert(key, value) }
        for state in ["", "PointerOver", "Pressed", "Selected", "SelectedPointerOver", "SelectedPressed"] {
            set("ListViewItemBackground" + state, clear)
        }
        set("ListViewItemSelectionIndicatorVisualEnabled", false)
        set("ListViewItemSelectionIndicatorBrush", clear)
        set("ListViewItemSelectionIndicatorPointerOverBrush", clear)
        set("ListViewItemSelectionIndicatorPressedBrush", clear)
    }

    static func stylePlain(_ button: Button, isSelected: Bool = false) {
        let resources = button.resources
        func set(_ key: String, _ value: Any) { _ = resources?.insert(key, value) }
        let rest = isSelected ? WindowsTheme.selectedFill.brush : clear
        set("ButtonBackground", rest)
        set("ButtonBackgroundPointerOver", (isSelected ? WindowsTheme.selectedFill : WindowsTheme.hoverFill).brush)
        set("ButtonBackgroundPressed", WindowsTheme.selectedFill.brush)
        set("ButtonBackgroundDisabled", clear)
        set("ButtonBorderBrush", clear)
        set("ButtonBorderBrushPointerOver", clear)
        set("ButtonBorderBrushPressed", clear)
        set("ButtonBorderBrushDisabled", clear)
        button.background = rest
        button.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = CornerRadius(topLeft: rowCornerRadius, topRight: rowCornerRadius,
                                           bottomRight: rowCornerRadius, bottomLeft: rowCornerRadius)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
    }

    static func styleSearch(_ field: TextBox, cornerRadius: Double, fill: ThemeColor, isAddress: Bool = false) {
        field.cornerRadius = ConversationStyle.corners(cornerRadius)
        let resources = field.resources
        for key in ["TextControlBackground", "TextControlBackgroundPointerOver"] {
            _ = resources?.insert(key, fill.brush)
        }
        _ = resources?.insert("TextControlBorderBrush", WindowsTheme.separator.brush)
        _ = resources?.insert("TextControlBorderBrushPointerOver", WindowsTheme.strongSeparator.brush)
        _ = resources?.insert("TextControlBorderBrushFocused", WindowsTheme.strongSeparator.brush)
        field.borderBrush = WindowsTheme.separator.brush
        field.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        if isAddress { DroppedWords.replace(in: field) } else { DroppedWords.take(on: field) }
    }

    static func label(_ words: String, size: Double = labelFontSize, color: ThemeColor = WindowsTheme.secondaryText,
                      semibold: Bool = false) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = size
        block.foreground = color.brush
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        block.maxLines = 1
        block.verticalAlignment = .center
        if semibold { block.fontWeight = UWP.FontWeight(weight: 600) }
        return block
    }

    static func least(_ height: Double, of element: FrameworkElement) {
        element.minHeight = height
        if element.verticalAlignment == .stretch { element.verticalAlignment = .center }
    }

    static func leastSquare(_ side: Double, of element: FrameworkElement) {
        least(side, of: element)
        element.minWidth = side
        if element.horizontalAlignment == .stretch { element.horizontalAlignment = .center }
    }

    static func splitGlyph(isVertical: Bool) -> String { isVertical ? "\u{E78A}" : "\u{E89F}" }

    static func glyph(_ code: String, size: Double = 12, color: ThemeColor = WindowsTheme.text) -> FontIcon {
        let icon = FontIcon()
        icon.glyph = code
        icon.fontSize = size
        icon.foreground = color.brush
        return icon
    }

    static func showCaret(_ caret: FontIcon, isCollapsed: Bool, isHovering: Bool) {
        caret.glyph = isCollapsed ? "\u{E76C}" : "\u{E70D}"
        caret.opacity = isCollapsed || isHovering ? 1 : 0
    }

    static func columns(_ grid: Grid, _ widths: [GridLength]) {
        for width in widths {
            let column = ColumnDefinition()
            column.width = width
            grid.columnDefinitions.append(column)
        }
    }

    static func gap(_ width: Double, before parts: [FrameworkElement]) {
        for part in parts {
            let own = part.margin
            part.margin = Thickness(left: own.left + width, top: own.top, right: own.right, bottom: own.bottom)
        }
    }

    static func gap(_ width: Double, after part: FrameworkElement) {
        let own = part.margin
        part.margin = Thickness(left: own.left, top: own.top, right: own.right + width, bottom: own.bottom)
    }

    static let auto = GridLength(value: 0, gridUnitType: .auto)
    static let star = GridLength(value: 1, gridUnitType: .star)
    static func pixels(_ value: Double) -> GridLength { GridLength(value: value, gridUnitType: .pixel) }
    static func sign(_ side: Double, size: Double) -> GridLength { pixels(TextScale.shared.value.room(side, holding: size)) }
    static func words(_ value: Double, size: Double, atMost widest: Double) -> GridLength {
        pixels(TextScale.shared.value.width(value, holding: size, atMost: widest))
    }
    static func words(_ value: Double, size: Double) -> GridLength { pixels((value * TextScale.shared.value.ratio(size)).rounded(.up)) }
}

@MainActor
final class SidebarList {
    let view = ListView()
    private(set) var keys: [String] = []
    private var rows: [SidebarItem] = []
    var onPick: (String) -> Void = { _ in }
    var onPickShown: () -> Void = {}
    var isQuiet = false
    var stepsPast: Set<String> = []
    var makeMore: (_ atEnd: Bool) -> Bool = { _ in false }
    private var chosenKey: String?

    init() {
        view.selectionMode = .single
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        try? ScrollViewer.setVerticalScrollMode(view, .disabled)
        try? ScrollViewer.setVerticalScrollBarVisibility(view, .disabled)
        try? ScrollViewer.setHorizontalScrollMode(view, .disabled)
        try? ScrollViewer.setHorizontalScrollBarVisibility(view, .disabled)
        view.itemContainerTransitions?.clear()
        SidebarStyle.styleRows(of: view)
        view.selectionChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.markPlates()
            guard !self.isQuiet else { return }
            let index = Int(self.view.selectedIndex)
            guard self.keys.indices.contains(index) else { return self.choose(self.chosenKey) }
            guard !self.rows[index].plate.isHovering || !PressOnce.repeatsUnfolding else { return self.choose(self.chosenKey) }
            self.onPick(self.keys[index])
        }
        view.tapped.addHandler { [weak self] _, args in
            guard let self, let key = self.pressedKey(args?.originalSource), key == self.chosenKey else { return }
            self.pickShown(key)
        }
    }

    private func pickShown(_ key: String) {
        Task { @MainActor [weak self] in
            if let self, self.chosenKey == key { self.onPickShown() }
        }
    }

    private func pressedKey(_ pressed: Any?) -> String? {
        var above = pressed as? DependencyObject
        while let part = above, part != view {
            if part is WinUI.Control { return (part as? ListViewItem).flatMap(index).map { keys[$0] } }
            above = try? VisualTreeHelper.getParent(part)
        }
        return nil
    }

    func enter(_ place: Int) {
        guard keys.indices.contains(place) else { return }
        let key = keys[place]
        if !Self.isShown(key, chosen: chosenKey) { onPick(key) }
        if Self.isShown(key, chosen: chosenKey) { pickShown(key) }
    }

    nonisolated static func isShown(_ key: String, chosen: String?) -> Bool { key == chosen && !key.hasPrefix("family:") }

    typealias Row = (key: String, item: SidebarItem)

    static func take(_ plans: [(list: SidebarList, rows: [Row])]) {
        let changed = plans.map { ($0.list, $0.rows, $0.list.steps(to: $0.rows)) }
        for (list, _, steps) in changed { list.drop(steps.removals) }
        for (list, rows, steps) in changed { list.add(rows, at: steps.insertions) }
    }

    func take(_ rows: [Row]) { Self.take([(self, rows)]) }

    private func steps(to new: [Row]) -> SidebarListSteps {
        SidebarListSteps(from: Array(zip(keys, rows)), to: new.map { ($0.key, $0.item) }) { old, next in
            old.0 == next.0 && old.1.plate === next.1.plate
        }
    }

    private func drop(_ places: [Int]) {
        guard !places.isEmpty else { return }
        isQuiet = true
        for place in places {
            keys.remove(at: place)
            rows.remove(at: place).plate.isChosen = false
            view.items.removeAt(UInt32(place))
        }
        markPlates()
        isQuiet = false
    }

    private func add(_ new: [Row], at places: [Int]) {
        guard !places.isEmpty else { return }
        isQuiet = true
        for place in places {
            keys.insert(new[place].key, at: place)
            rows.insert(new[place].item, at: place)
            view.items.insertAt(UInt32(place), new[place].item.view)
        }
        markPlates()
        isQuiet = false
    }

    func empty() {
        isQuiet = true
        view.items.clear()
        keys = []
        for row in rows { row.plate.isChosen = false }
        rows = []
        isQuiet = false
    }

    func fill(_ filled: [Row]) {
        isQuiet = true
        for row in filled { view.items.append(row.item.view) }
        keys = filled.map(\.key)
        rows = filled.map(\.item)
        markPlates()
        isQuiet = false
    }

    private func markPlates() {
        let index = Int(view.selectedIndex)
        for (place, row) in rows.enumerated() { row.plate.isChosen = place == index }
    }

    var chosenRow: ListViewItem? {
        let index = Int(view.selectedIndex)
        return rows.indices.contains(index) ? rows[index].view : nil
    }

    func expectedPlace(_ list: (top: Double, height: Double)?) -> (top: Double, height: Double)? {
        let index = Int(view.selectedIndex)
        guard let list, rows.indices.contains(index) else { return nil }
        let height = list.height / Double(rows.count)
        return (list.top + height * Double(index), height)
    }

    var listed: [(key: String, view: ListViewItem)] { zip(keys, rows).map { ($0, $1.view) } }

    func index(of row: ListViewItem) -> Int? {
        let index = Int((try? view.indexFromContainer(row)) ?? -1)
        return keys.indices.contains(index) ? index : nil
    }

    func step(to index: Int) {
        guard rows.indices.contains(index) else { return }
        if !rows[index].view.isLoaded { try? view.updateLayout() }
        guard rows.indices.contains(index) else { return }
        let opens = !stepsPast.contains(keys[index])
        SidebarRowSteps.step(to: rows[index].view, opens: opens)
        if opens { view.selectedIndex = Int32(index) }
    }

    func choose(_ key: String?) {
        chosenKey = key
        let index = key.flatMap { keys.firstIndex(of: $0) } ?? -1
        guard Int(view.selectedIndex) != index else { return }
        isQuiet = true
        view.selectedIndex = Int32(index)
        isQuiet = false
    }

    static func actionRow(glyph: String, title: String, height: Double = SidebarStyle.rowHeight,
                          weight: UInt16 = 400, glyphSize: Double = 14,
                          glyphColor: ThemeColor = WindowsTheme.text, chosenGlyph: String? = nil) -> SidebarItem {
        let grid = Grid()
        SidebarStyle.least(height, of: grid)
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        let item = ListViewItem()
        let plate = SidebarList.shape(item, around: grid)
        let mark = SidebarStyle.glyph(glyph, size: glyphSize, color: glyphColor)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        grid.children.append(mark)
        let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
        words.fontWeight = UWP.FontWeight(weight: weight)
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        plate.onChosen = { isChosen in
            mark.glyph = isChosen ? chosenGlyph ?? glyph : glyph
            mark.foreground = (isChosen ? WindowsTheme.accentText : glyphColor).brush
            words.fontWeight = UWP.FontWeight(weight: isChosen ? 600 : weight)
        }
        item.content = grid
        try? AutomationProperties.setName(item, title)
        return SidebarItem(view: item, plate: plate)
    }

    static func shape(_ item: ListViewItem, around content: Grid, cornerRadius: Double = SidebarStyle.rowCornerRadius,
                      isOutlined: Bool = true) -> SidebarRowPlate {
        let plate = SidebarRowPlate(cornerRadius: cornerRadius, isOutlined: isOutlined)
        try? Grid.setColumnSpan(plate.view, Int32(max(content.columnDefinitions.count, 1)))
        content.children.append(plate.view)
        plate.follow(item)
        item.minHeight = 0
        item.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        item.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset,
                                bottom: SidebarStyle.rowSpacing)
        item.horizontalContentAlignment = .stretch
        item.cornerRadius = ConversationStyle.corners(cornerRadius)
        return plate
    }
}

struct SidebarItem {
    let view: ListViewItem
    let plate: SidebarRowPlate
}

@MainActor
final class SidebarRowPlate {
    let view = Border()
    private(set) var isHovering = false
    var onChosen: (Bool) -> Void = { _ in }
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            draw()
            onChosen(isChosen)
        }
    }
    var isMarked = false {
        didSet { if isMarked != oldValue { draw() } }
    }

    init(cornerRadius: Double = SidebarStyle.rowCornerRadius, isOutlined: Bool = true) {
        view.isHitTestVisible = false
        view.margin = Thickness(left: 0, top: 0, right: -SidebarStyle.rowTrailingPadding, bottom: 0)
        view.cornerRadius = ConversationStyle.corners(cornerRadius)
        let thickness = isOutlined && !NewDesign.shows(.sidebarRows) ? SidebarStyle.outlineThickness : 0
        view.borderThickness = Thickness(left: thickness, top: thickness, right: thickness, bottom: thickness)
        draw()
    }

    func follow(_ item: ListViewItem) {
        item.pointerEntered.addHandler { [self] _, _ in
            isHovering = true
            draw()
        }
        item.pointerExited.addHandler { [self] _, _ in
            isHovering = false
            draw()
        }
    }

    private func draw() {
        view.background = isChosen || isMarked ? WindowsTheme.selectedFill.brush
            : isHovering ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
        view.borderBrush = isChosen ? WindowsTheme.separator.brush : SidebarStyle.clear
    }
}

@MainActor
final class SidebarTaskRow {
    enum Mark: Equatable {
        case harness(HarnessKind)
        case split(isVertical: Bool)
    }

    struct State: Equatable {
        var title: String
        var subtitle: String?
        var mark: Mark
        var isUnread: Bool
        var status: SidebarTaskStatus?
        var idleStatus: String?
        var place: SidebarFamilyPlace?
        var isFamilyFolded: Bool?
        var isOffline = false
        var worktree: String?
        var members: [Member] = []
        var endMark: SidebarRowMark?

        struct Member: Equatable {
            var id: UUID
            var title: String
            var help: String
        }

        var spokenName: String {
            guard members.isEmpty else {
                return L10n.format("Split view: %@", members.map(\.title).joined(separator: ", "))
            }
            return if case let .harness(harness) = mark { "\(title), \(harness.displayName)" } else { title }
        }

        func spokenStatus(_ facts: SidebarRowFacts) -> String {
            ([status?.accessibilityName ?? idleStatus,
              SidebarEndMark.mark(endMark, with: facts.pullRequest) == .blocked ? SidebarRowMark.blocked.title : nil,
              isUnread && status != .unread ? SidebarTaskStatus.unread.accessibilityName : nil,
              subtitle, place == nil ? nil : L10n.string("Nested session")].compactMap(\.self)
                + facts.spoken(worktree: worktree)).joined(separator: ", ")
        }

        func titleWeight(isChosen: Bool) -> UInt16 {
            if isUnread { return 600 }
            guard NewDesign.shows(.sidebarRows), members.isEmpty else { return 400 }
            return endMark == .needsAnswer ? 600 : isChosen ? 500 : 400
        }
    }

    let entry: SidebarItem
    private static let nameDelay: Swift.Duration = .milliseconds(500)
    private let grid = Grid()
    private let guides = Grid()
    private let mark = Border()
    private let words = StackPanel()
    private let title = TextBlock()
    private var caret: SidebarFamilyCaret?
    private var isHovering = false
    private var hasKeyboard = false
    private let family: @MainActor () -> TaskActions.Family?
    private let subtitle = SidebarStyle.label("", size: 12)
    private lazy var end = SidebarRowEnd { [weak self] in
        guard let self, let actions = self.actions else { return SidebarRowFacts() }
        return actions.rowFacts(of: self.isSplit ? self.drawn?.members.map(\.id) ?? [] : [self.id], isTask: !self.isSplit)
    }
    private var drawn: State?
    private(set) weak var actions: TaskActions?
    func setPaused(_ paused: Bool) { end.setPaused(paused) }
    private var readingAhead: Task<Void, Never>?
    private var naming: Task<Void, Never>?
    private var isNamedByKeys = false
    let id: UUID
    let isSplit: Bool

    init(id: UUID, isSplit: Bool = false, actions: TaskActions?, family: @escaping @MainActor () -> TaskActions.Family?) {
        self.id = id
        self.isSplit = isSplit
        self.family = family
        SidebarStyle.least(SidebarStyle.rowHeight, of: grid)
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let item = ListViewItem()
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid))
        guides.isHitTestVisible = false
        try? Grid.setColumnSpan(guides, 3)
        grid.children.append(guides)
        mark.width = SidebarStyle.gutterWidth
        grid.children.append(mark)
        title.fontSize = SidebarStyle.titleFontSize
        title.foreground = WindowsTheme.text.brush
        title.textWrapping = .noWrap
        title.textTrimming = .characterEllipsis
        title.maxLines = 1
        words.verticalAlignment = .center
        words.spacing = 1
        words.children.append(title)
        subtitle.visibility = .collapsed
        words.children.append(subtitle)
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        try? Grid.setColumn(end.view, 2)
        grid.children.append(end.view)
        end.onFacts = { [weak self] in self?.describe() }
        if NewDesign.shows(.sidebarRows) { entry.plate.onChosen = { [weak self] _ in self?.weigh() } }
        item.content = grid
        grid.background = SidebarStyle.clear
        item.pointerEntered.addHandler { [weak self] _, args in
            if args?.pointer?.pointerDeviceType != .touch { self?.hover(true) }
        }
        item.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args, args.pointer?.pointerDeviceType != .touch,
                  let place = try? args.getCurrentPoint(self.entry.view).position else { return }
            self.point(atEnd: Double(place.x) >= self.entry.view.actualWidth - Double(SidebarHoverCardMetrics.immediateWidth))
        }
        item.pointerExited.addHandler { [weak self] _, _ in self?.leave() }
        item.unloaded.addHandler { [weak self] _, _ in self?.leave() }
        item.gotFocus.addHandler { [weak self] _, _ in self?.nameByKeys() }
        item.lostFocus.addHandler { [weak self] _, _ in self?.leaveName() }
        item.contextRequested.addHandler { [weak self] _, _ in self?.actions?.hoverCard?.dismiss() }
        grid.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let open = isSplit ? self.actions?.openSplitInNewTab : self.actions?.openInNewTab,
                  let pressed = try? args.getCurrentPoint(self.grid).properties,
                  pressed.isMiddleButtonPressed || (pressed.isLeftButtonPressed && TaskKeys.isControlDown) else { return }
            args.handled = true
            open(id)
        }
        offerMenu(actions, id: id, family: family)
        if !isSplit { actions?.drag?.offer(on: grid, within: item) { [weak self] in self?.dragStart } }
    }

    private var dragStart: TaskDrag.Start? {
        guard let drawn else { return nil }
        let harness: HarnessKind? = if case let .harness(kind) = drawn.mark { kind } else { nil }
        return .init(subject: .listedTask(id), preview: .init(title: drawn.title, harness: harness))
    }

    var depth: Int { drawn?.place?.depth ?? 0 }
    var memberIDs: Set<UUID> { Set(drawn?.members.map(\.id) ?? []) }

    func offerMenu(_ actions: TaskActions?, id: UUID,
                   family: @escaping @MainActor () -> TaskActions.Family? = { nil }) {
        guard self.actions == nil, let actions else { return }
        self.actions = actions
        let menu = isSplit ? actions.splitRowMenu(for: id) : actions.rowMenu(for: id, family: family)
        entry.view.contextFlyout = menu
        var startNested: (@MainActor () -> Void)?
        if !isSplit, actions.startsNestedTasks { startNested = { [weak actions] in actions?.startNested(under: id) } }
        end.offer(menu: menu, startNested: startNested, split: isSplit ? actions.splitRowButtons(for: id) : nil)
        end.onButton = { [weak actions] in actions?.hoverCard?.dismiss() }
        if drawn != nil { end.follow() }
    }

    private var hoverContent: SidebarHoverCardContent? {
        isSplit ? nil : actions?.hoverContent(of: id, status: drawn?.status, facts: end.facts)
    }

    func shows(_ title: String) -> Bool { drawn?.title == title }

    func point(atEnd: Bool) {
        guard let card = actions?.hoverCard, let content = hoverContent else { return }
        card.pointed(at: entry.view, content: content, atEnd: atEnd)
    }

    private var showsCutTitle: Bool { entry.view.focusState == .keyboard && title.isTextTrimmed }

    private func nameByKeys() {
        guard !isSplit, showsCutTitle else { return }
        naming?.cancel()
        naming = Task { [weak self] in
            try? await Task.sleep(for: Self.nameDelay)
            guard !Task.isCancelled, let self, self.showsCutTitle, ScreenReader.isInFront(self.entry.view),
                  let card = self.actions?.hoverCard, let content = self.hoverContent else { return }
            self.isNamedByKeys = true
            card.focused(self.entry.view, content: content)
        }
    }

    private func leaveName() {
        naming?.cancel()
        naming = nil
        guard isNamedByKeys else { return }
        isNamedByKeys = false
        actions?.hoverCard?.left(id)
    }

    func leave() {
        leaveName()
        hover(false)
        actions?.hoverCard?.left(id)
    }

    private func showFamily(_ isFolded: Bool?) {
        if isFolded != nil, caret == nil { addCaret() }
        caret?.show(isFolded: isFolded)
    }

    private func addCaret() {
        let made = SidebarFamilyCaret { [weak self] in
            self?.actions?.hoverCard?.dismiss()
            self?.family()?.toggle()
        }
        let line = Grid()
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        words.children.removeAt(0)
        line.children.append(title)
        try? Grid.setColumn(made.view, 1)
        line.children.append(made.view)
        words.children.insertAt(0, line)
        entry.view.gotFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = self?.entry.view.focusState == .keyboard
            self?.placeCaret()
        }
        entry.view.lostFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = false
            self?.placeCaret()
        }
        caret = made
        placeCaret()
    }

    private func placeCaret() { caret?.show(isNear: isHovering || hasKeyboard) }

    func hover(_ isOver: Bool) {
        isHovering = isOver
        placeCaret()
        end.hover(isOver)
        readingAhead?.cancel()
        readingAhead = nil
        guard isOver, !isSplit, !entry.plate.isChosen else { return }
        readingAhead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            await self.actions?.readAhead(self.id)
        }
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        let before = drawn
        drawn = state
        if before?.mark != state.mark { mark.child = Self.icon(state.mark) }
        let height = state.subtitle == nil ? SidebarStyle.rowHeight : SidebarStyle.twoLineRowHeight
        if before?.subtitle != state.subtitle {
            subtitle.text = state.subtitle ?? ""
            subtitle.visibility = state.subtitle == nil ? .collapsed : .visible
        }
        if before?.place != state.place || before?.subtitle != state.subtitle {
            let depth = Double(state.place?.depth ?? 0)
            mark.margin = Thickness(left: depth * SidebarStyle.familyIndent, top: 0, right: 0, bottom: 0)
            SidebarFamilyGuide.draw(state.place, in: guides, height: height, holding: SidebarStyle.titleFontSize)
            reachNextRow(state.place?.continuingLevels.isEmpty == false, height: height)
        }
        if before?.isFamilyFolded != state.isFamilyFolded { showFamily(state.isFamilyFolded) }
        if before?.title != state.title || before?.members != state.members || before?.mark != state.mark {
            title.text = state.title
            try? AutomationProperties.setName(entry.view, state.spokenName)
        }
        if before?.isUnread != state.isUnread || before?.endMark != state.endMark { weigh() }
        if before == nil || before?.status != state.status || before?.worktree != state.worktree
            || before?.endMark != state.endMark {
            end.show(status: state.status, isWorktree: state.worktree != nil, mark: state.endMark)
        }
        if let before, before.members.map(\.id) != state.members.map(\.id) { end.follow() }
        if before?.isOffline != state.isOffline { grid.opacity = state.isOffline ? 0.55 : 1 }
        describe()
    }

    private func weigh() {
        guard let drawn else { return }
        title.fontWeight = UWP.FontWeight(weight: drawn.titleWeight(isChosen: entry.plate.isChosen))
    }

    private func reachNextRow(_ reaches: Bool, height: Double) {
        let gap = SidebarStyle.rowSpacing, inside = reaches ? gap : 0
        SidebarStyle.least(height + inside, of: grid)
        grid.padding = Thickness(left: 0, top: 0, right: 0, bottom: inside)
        guides.margin = Thickness(left: 0, top: 0, right: 0, bottom: -inside)
        entry.view.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: gap - inside)
    }

    private func describe() {
        guard let state = drawn else { return }
        try? AutomationProperties.setItemStatus(entry.view, state.spokenStatus(end.facts))
        if let card = actions?.hoverCard, !isSplit {
            if card.follows(id), let content = hoverContent { card.changed(content) }
            return
        }
        let status = state.members.isEmpty ? state.status.map { [$0.help] } ?? [] : state.members.map(\.help)
        var help = [state.title]
        if let subtitle = state.subtitle { help.append(subtitle) }
        help += status
        help += end.facts.help(worktree: state.worktree)
        try? ToolTipService.setToolTip(entry.view, help.joined(separator: "\n"))
    }

    private static func icon(_ mark: Mark) -> UIElement? {
        switch mark {
        case let .harness(harness): return HarnessIcon.element(for: harness)
        case let .split(isVertical):
            let icon = SidebarStyle.glyph(SidebarStyle.splitGlyph(isVertical: isVertical), size: 11,
                                          color: WindowsTheme.secondaryText)
            icon.horizontalAlignment = .center
            icon.verticalAlignment = .center
            return icon
        }
    }
}

@MainActor
enum SidebarStatusMark {
    private static let success = ThemeColor(light: .rgb(0.141, 0.541, 0.239), dark: .rgb(0.196, 0.843, 0.294), design: \.ok)
    private static let warning = ThemeColor(light: .rgb(0.780, 0.361, 0.0), dark: .rgb(1.00, 0.62, 0.04), design: \.warn)

    static func view(_ status: SidebarTaskStatus) -> FrameworkElement {
        switch status {
        case .awaitingApproval: dot(success)
        case .needsInput: dot(warning)
        case .waitingInBrowser: symbol("\u{E774}", warning)
        case .failed: symbol(ConversationStyle.Glyph.warning, SidebarStyle.red)
        case .usageLimit: symbol("\u{EC4A}", warning)
        case .running: SharedMotion.dots.moving(dot(WindowsTheme.secondaryText))
        case .reconnecting: symbol("\u{E895}", WindowsTheme.secondaryText)
        case .unread: dot(WindowsTheme.accent)
        }
    }

    private static func dot(_ color: ThemeColor) -> FrameworkElement {
        let dot = Ellipse()
        dot.width = SidebarStyle.statusDotSize
        dot.height = SidebarStyle.statusDotSize
        dot.fill = color.brush
        dot.horizontalAlignment = .center
        dot.verticalAlignment = .center
        return dot
    }

    private static func symbol(_ glyph: String, _ color: ThemeColor) -> FrameworkElement {
        let icon = SidebarStyle.glyph(glyph, size: 10, color: color)
        icon.horizontalAlignment = .center
        icon.verticalAlignment = .center
        return icon
    }
}

@MainActor
enum SidebarFamilyGuide {
    static func draw(_ place: SidebarFamilyPlace?, in guides: Grid, height: Double, holding words: Double) {
        guides.children.clear()
        guard let place else { return }
        let middle = (TextScale.shared.value.height(height, holding: words, around: 0) / 2).rounded(.down)
        for level in place.continuingLevels.sorted() where level < place.depth {
            guides.children.append(line(x: x(level), top: -1, height: nil))
        }
        let elbow = Border()
        elbow.horizontalAlignment = .left
        elbow.verticalAlignment = .top
        elbow.width = SidebarStyle.familyGuideLength + 1
        elbow.height = middle + 2
        elbow.margin = Thickness(left: x(place.depth), top: -1, right: 0, bottom: 0)
        elbow.borderBrush = SidebarStyle.familyGuide.brush
        elbow.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 1)
        elbow.cornerRadius = CornerRadius(topLeft: 0, topRight: 0, bottomRight: 0,
                                          bottomLeft: SidebarStyle.familyGuideRadius)
        guides.children.append(elbow)
        if place.continuingLevels.contains(place.depth) {
            guides.children.append(line(x: x(place.depth), top: middle - SidebarStyle.familyGuideRadius, height: nil))
        }
    }

    private static func x(_ level: Int) -> Double {
        Double(level - 1) * SidebarStyle.familyIndent + SidebarStyle.gutterWidth / 2
    }

    private static func line(x: Double, top: Double, height: Double?) -> Rectangle {
        let line = Rectangle()
        line.width = 1
        line.horizontalAlignment = .left
        line.verticalAlignment = .stretch
        line.margin = Thickness(left: x, top: top, right: 0, bottom: 0)
        line.fill = SidebarStyle.familyGuide.brush
        return line
    }
}

@MainActor
final class SidebarFamilySummaryRow {
    struct State: Equatable {
        var counts: SidebarFamilySummary
        var showsMore: Bool
    }

    let entry: SidebarItem
    private let grid = Grid()
    private let words = TextBlock()
    private let end = Grid()
    private var drawn: State?

    init() {
        SidebarStyle.least(SidebarStyle.secondaryLineHeight, of: grid)
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto])
        let item = ListViewItem()
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid))
        let guides = Grid()
        guides.isHitTestVisible = false
        try? Grid.setColumnSpan(guides, 2)
        SidebarFamilyGuide.draw(SidebarFamilyPlace(depth: 1), in: guides, height: SidebarStyle.secondaryLineHeight,
                                holding: SidebarStyle.labelFontSize)
        grid.children.append(guides)
        words.fontSize = SidebarStyle.labelFontSize
        words.foreground = WindowsTheme.secondaryText.brush
        words.textWrapping = .noWrap
        words.textTrimming = .characterEllipsis
        words.maxLines = 1
        words.verticalAlignment = .center
        words.margin = Thickness(left: SidebarStyle.familyIndent + (SidebarStyle.gutterWidth - 16) / 2, top: 0,
                                 right: 4, bottom: 0)
        grid.children.append(words)
        SidebarStyle.leastSquare(14, of: end)
        try? Grid.setColumn(end, 1)
        grid.children.append(end)
        item.content = grid
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        drawn = state
        let counts = state.counts
        let details = SidebarFamilySummary.detailTexts(counts)
        words.inlines.clear()
        func add(_ text: String, color: ThemeColor? = nil, size: Double? = nil) {
            let run = Run()
            run.text = text
            if let color { run.foreground = color.brush }
            if let size { run.fontSize = size }
            words.inlines.append(run)
        }
        add(SidebarFamilySummary.sessionsText(counts.sessions, more: state.showsMore))
        if let failed = details.failed { add(" · " + failed) }
        if let new = details.new {
            add(" · ")
            add("\u{25CF}", color: WindowsTheme.accent, size: 7)
            add(" " + new)
        }
        if let working = details.working { add(" · " + working) }
        end.children.clear()
        if counts.failed > 0 { end.children.append(SidebarStatusMark.view(.failed(message: nil))) }
        try? AutomationProperties.setName(entry.view, SidebarFamilySummary.accessibilityLabel(counts, more: state.showsMore))
        try? ToolTipService.setToolTip(entry.view, SidebarFamilySummary.help(counts, more: state.showsMore))
    }
}
