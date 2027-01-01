import Foundation
import UWP
import WinUI

@MainActor
final class DesignModelPickerPanel {
    typealias Map = WindowsDesignPickerMap

    let view = StackPanel()
    let foot: DesignModelPickerFoot
    var onRecent: @MainActor (ModelPickerCombination) -> Void = { _ in }
    var onHarness: @MainActor (HarnessKind) -> Void = { _ in }
    var onModel: @MainActor (String) -> Void = { _ in }
    var onStepEffort: @MainActor (Int) -> Void = { _ in }
    var onRetry: @MainActor () -> Void = {}
    private let room: WindowsDesignPickerRoom
    let note: DesignPickerNote
    private var hasRecents: Bool { !layout.recents.isEmpty }
    private let recentRule = DesignParts.rule()
    private let recentPlace: WinUI.Panel
    private let harnesses: DesignPickerHarnesses?
    private let models = DesignPickerModels()
    private let middle = Grid()
    private let column = Grid()
    private let searchPlace = Border()
    private let status = StackPanel()
    private let footRule = DesignParts.rule()
    private var whole: ScrollViewer?
    private var modelScroller: ScrollViewer?
    private var entry: DesignEntry?
    private var search = ""
    private var landed: Map.Spot?
    private var recents: [DesignPickerRow] = []
    private var shownRecents: [ModelPickerLayout.Recent] = []
    private var shownArea: ModelPickerLayout.ModelArea?
    private var statusFocus: WinUI.Control?
    private var layout: ModelPickerLayout
    private var listPlace = NewPlace()
    private var modelPlace = NewPlace()

    init(room: WindowsDesignPickerRoom, layout: ModelPickerLayout, manage: (@MainActor () -> Void)?) {
        self.room = room
        self.layout = layout
        recentPlace = room.isFolded ? StackPanel() : Grid()
        harnesses = layout.showsHarnesses ? DesignPickerHarnesses(manage: manage) : nil
        foot = DesignModelPickerFoot(width: room.width, isFolded: room.isFolded)
        note = DesignPickerNote(width: room.width)
        view.width = room.width
        try? AutomationProperties.setName(view, L10n.string("Select model"))
        buildRecents()
        buildColumn()
        if room.isFolded { fold() } else { stand() }
        view.children.append(footRule)
        view.children.append(foot.view)
        view.children.append(note.view)
        harnesses?.onChoose = { [weak self] kind in
            guard let self, self.listPlace.takesPress else { return }
            self.onHarness(kind)
        }
        models.onChoose = { [weak self] value in
            guard let self, self.modelPlace.takesPress else { return }
            self.onModel(value)
        }
    }

    func appear() {
        listPlace.appear()
        modelPlace.appear()
    }

    var takesPress: Bool { listPlace.takesPress }

    func show(_ next: ModelPickerLayout, effort: String?, account: DesignModelPickerAccount?) {
        layout = next
        showRecents(next.recents)
        harnesses?.show(next.harnesses)
        showArea(next.area)
        showSearch(next.showsSearch)
        showModels()
        foot.show(next, effort: effort, account: account)
        footRule.visibility = foot.view.visibility
        let hasFoot = foot.view.visibility == .visible
        whole?.maxHeight = room.whole(hasFoot: hasFoot, note: note.height)
        if !room.isFolded {
            middle.maxHeight = room.middle(hasRecents: hasRecents, hasFoot: hasFoot, note: note.height)
            if search.isEmpty { middle.minHeight = 0 }
        }
        guard view.isLoaded else { return }
        settle()
    }

    func settle() {
        try? view.updateLayout()
        foot.arrange()
    }

    func leave() { models.stop() }

    func clearSearch() {
        guard !search.isEmpty else { return }
        entry?.text = ""
        searched("")
    }

    private func buildRecents() {
        recentPlace.visibility = .collapsed
        recentRule.visibility = .collapsed
        try? AutomationProperties.setName(recentPlace, L10n.string("Recent"))
        recentPlace.margin = DesignParts.even(12)
        if let stack = recentPlace as? StackPanel { stack.spacing = 8 }
        if let grid = recentPlace as? Grid { grid.columnSpacing = 8 }
    }

    private func buildColumn() {
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            column.rowDefinitions.append(row)
        }
        searchPlace.padding = DesignParts.sides(8, 8, 8, 4)
        searchPlace.visibility = .collapsed
        column.children.append(searchPlace)
        let list: FrameworkElement
        if room.isFolded {
            list = models.view
        } else {
            let scroller = Self.scroller(models.view)
            modelScroller = scroller
            list = scroller
        }
        try? Grid.setRow(list, 1)
        column.children.append(list)
        status.visibility = .collapsed
        status.spacing = 4
        try? Grid.setRow(status, 1)
        column.children.append(status)
    }

    private func stand() {
        view.children.append(recentPlace)
        view.children.append(recentRule)
        if let harnesses {
            let line = Border(), list = Self.scroller(harnesses.view)
            line.width = 1
            line.background = WindowsTheme.separator.brush
            SidebarStyle.columns(middle, [SidebarStyle.pixels(room.harnessWidth), SidebarStyle.auto, SidebarStyle.star])
            try? Grid.setColumn(line, 1)
            try? Grid.setColumn(column, 2)
            middle.children.append(list)
            middle.children.append(line)
        }
        middle.children.append(column)
        view.children.append(middle)
    }

    private func fold() {
        let stack = StackPanel()
        stack.children.append(recentPlace)
        stack.children.append(recentRule)
        if let harnesses {
            stack.children.append(harnesses.view)
            stack.children.append(DesignParts.rule())
        }
        stack.children.append(column)
        let scroller = Self.scroller(stack)
        whole = scroller
        view.children.append(scroller)
    }

    private static func scroller(_ content: UIElement) -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = content
        return scroller
    }

    private func showRecents(_ next: [ModelPickerLayout.Recent]) {
        guard next != shownRecents else { return }
        recentPlace.visibility = next.isEmpty ? .collapsed : .visible
        recentRule.visibility = recentPlace.visibility
        let isSame = next.map(\.combination) == shownRecents.map(\.combination)
            && next.map(\.modelName) == shownRecents.map(\.modelName)
            && next.map(\.effortName) == shownRecents.map(\.effortName)
        shownRecents = next
        if !isSame {
            recentPlace.children.clear()
            if let grid = recentPlace as? Grid {
                grid.columnDefinitions.clear()
                SidebarStyle.columns(grid, next.map { _ in SidebarStyle.star })
            }
            recents = next.map(recentRow)
        }
        for (row, recent) in zip(recents, next) { row.isSelected = recent.isCurrent }
    }

    private func recentRow(_ recent: ModelPickerLayout.Recent) -> DesignPickerRow {
        let combination = recent.combination
        let row = DesignPickerRow(.recent, recent.modelName, icon: HarnessIcon.element(for: combination.harness, size: 16),
                                  height: Double(DesignPickerMetrics.recent)) { [weak self] in
            guard let self, self.listPlace.takesPress else { return }
            self.onRecent(combination)
        }
        if let effort = recent.effortName { row.showDetails([(effort, false)]) }
        row.showKey(recent.key)
        row.tellPosition(recent.index, of: layout.recents.count)
        try? AutomationProperties.setName(row.button, [combination.harness.displayName, recent.modelName, recent.effortName]
            .compactMap(\.self).joined(separator: ", "))
        try? AutomationProperties.setHelpText(row.button, "")
        if !room.isFolded { try? Grid.setColumn(row.place, Int32(recent.index)) }
        recentPlace.children.append(row.place)
        return row
    }

    private func showArea(_ area: ModelPickerLayout.ModelArea) {
        guard area != shownArea else { return }
        shownArea = area
        let showsRows = area == .rows
        (modelScroller ?? models.view as FrameworkElement).visibility = showsRows ? .visible : .collapsed
        status.visibility = showsRows ? .collapsed : .visible
        status.children.clear()
        statusFocus = nil
        column.minHeight = showsRows ? 0 : 92
        switch area {
        case .rows: break
        case .loading:
            let ring = ConversationStyle.spinner(size: 16)
            ring.horizontalAlignment = .center
            ring.margin = DesignParts.even(20)
            ring.isTabStop = true
            try? AutomationProperties.setName(ring, L10n.string("Loading"))
            status.children.append(ring)
            statusFocus = ring
        case .startsWithDefault:
            status.children.append(Self.note(L10n.string("Starts with the default model.")))
        case .unavailable:
            status.children.append(Self.note(L10n.string("Models unavailable")))
            let retry = DesignParts.button(L10n.string("Retry"), size: .small) { [weak self] in
                PressOnce.act { self?.onRetry() }
            }
            retry.horizontalAlignment = .left
            retry.margin = DesignParts.sides(12, 0, 12, 12)
            status.children.append(retry)
            statusFocus = retry
        }
    }

    private static func note(_ words: String) -> TextBlock {
        let note = ConversationStyle.prose(words, size: DesignParts.wordSize, tone: .secondary, selectable: false)
        note.margin = DesignParts.sides(20, 14)
        return note
    }

    private func showSearch(_ isShown: Bool) {
        searchPlace.visibility = isShown ? .visible : .collapsed
        guard isShown else { return clearSearch() }
        guard entry == nil else { return }
        let entry = DesignEntry(L10n.string("Search models"), kind: .search)
        entry.onChange = { [weak self] in self?.searched($0) }
        searchPlace.child = entry.view
        self.entry = entry
    }

    private func searched(_ text: String) {
        guard text != search else { return }
        if search.isEmpty, !room.isFolded { middle.minHeight = min(middle.actualHeight, middle.maxHeight) }
        search = text
        if text.isEmpty { middle.minHeight = 0 }
        showModels()
    }

    private func showModels() {
        guard layout.area == .rows else { return }
        let rows = layout.models(matching: search)
        if models.show(rows) { modelPlace.appear() }
        let isMissing = rows.isEmpty && !search.isEmpty
        if isMissing, status.children.size == 0 {
            status.children.append(Self.note(L10n.string("No results")))
        } else if !isMissing, status.children.size > 0 {
            status.children.clear()
        }
        status.visibility = isMissing ? .visible : .collapsed
    }

    private var map: Map {
        Map(recents: recents.count, harnesses: harnesses?.count ?? 0, models: layout.area == .rows ? models.rows.count : 0,
            showsSearch: layout.showsSearch, isFolded: room.isFolded, chosenHarness: harnesses?.chosen ?? 0,
            chosenModel: models.chosen)
    }

    private var held: Map.Spot? {
        if let index = models.held { return .model(index) }
        if let index = harnesses?.held { return .harness(index) }
        if let index = recents.firstIndex(where: \.hasKeyboard) { return .recent(index) }
        return entry.map { $0.input.focusState != .unfocused } == true ? .search : nil
    }

    var hasKeyboard: Bool { held != nil || statusFocus.map { $0.focusState != .unfocused } == true }

    var standsBesideItsPlace: Bool { landed != nil && landed == held && landed != map.start && layout.area == .rows }

    func land(_ state: FocusState) {
        try? view.updateLayout()
        defer { landed = held }
        if layout.area != .rows, harnesses == nil, (try? statusFocus?.focus(state)) == true { return }
        if let start = map.start, focus(start, state) { return }
        _ = try? statusFocus?.focus(state)
    }

    @discardableResult
    private func focus(_ spot: Map.Spot, _ state: FocusState = .keyboard) -> Bool {
        switch spot {
        case let .recent(index): (try? recents[index].button.focus(state)) == true
        case let .harness(index): harnesses?.focus(index, state) == true
        case .search: (try? entry?.input.focus(state)) == true
        case let .model(index): models.focus(index, state)
        }
    }

    func take(_ args: KeyRoutedEventArgs) {
        let isTyping = args.originalSource is TextBox
        landed = nil
        if !args.keyStatus.wasKeyDown, args.key != .enter, args.key != .space {
            listPlace.wasUsed()
            modelPlace.wasUsed()
        }
        if let number = NumberKeys.number(args, in: .models),
           let index = Map.recent(number: number, of: shownRecents.count, isTyping: isTyping, search: search) {
            args.handled = true
            if !args.keyStatus.wasKeyDown { onRecent(shownRecents[index].combination) }
            return
        }
        guard !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
        if args.key == .escape, !search.isEmpty {
            args.handled = true
            focus(.search)
            clearSearch()
            return
        }
        guard let key = Self.key(args.key), let spot = held, let step = map.step(key, from: spot) else { return }
        args.handled = true
        switch step {
        case let .to(next): focus(next)
        case let .effort(offset): onStepEffort(offset)
        }
    }

    private static func key(_ key: VirtualKey) -> Map.Key? {
        switch key {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .home: .home
        case .end: .end
        default: nil
        }
    }
}
