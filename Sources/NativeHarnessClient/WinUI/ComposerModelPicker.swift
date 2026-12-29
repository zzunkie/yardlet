import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerModelPicker {
    struct Start {
        var atModels = false
        var byKeyboard = false
    }

    let flyout = Flyout()
    var start: @MainActor () -> Start = { Start() }
    var onPick: @MainActor (_ id: String, _ value: String, _ apply: ComposerApplyPath) -> Void = { _, _, _ in }

    private static let width: Double = 252
    private static let widest: Double = 420
    private static let listHeight: Double = 280
    private static let rowsAtOnce = 20
    private static let answerTime: Swift.Duration = .seconds(3)
    private var slot: ComposerModelSlot
    private var page: IntelligencePickerPage?
    private var opening = Start()
    private var pending: String?
    private var waiting: Task<Void, Never>?
    private var isBuilt = false
    private var showsKeyboard = false

    private let content = StackPanel()
    private let effortPage = StackPanel()
    private let modelName = ComposerParts.label("", color: WindowsTheme.text, weight: 600)
    private var modelRow: Button?
    private let effortLine = ComposerPickerParts.line()
    private let effort = StackPanel()
    private let levelName = ComposerParts.label("", color: WindowsTheme.text, weight: 600)
    private let trackRow = Grid()
    private let track = ComposerEffortTrack()
    private let ends = Grid()
    private var defaultButton: ComposerPickerCapsule?
    private var drawnDefault: ProviderCapabilityChoice?
    private let modelPage = StackPanel()
    private var back: Button?
    private let modelRows = StackPanel()
    private var rows: [Int: ComposerPickerRow] = [:]
    private var places: [Border] = []
    private var growing: Task<Void, Never>?
    private var drawnModels: [ProviderCapabilityChoice] = []
    private let speed = ComposerSpeedChoices()
    private let notice = Border()

    init(_ slot: ComposerModelSlot) {
        self.slot = slot
        content.margin = Thickness(left: 0, top: -9, right: 0, bottom: -11)
        content.xyFocusKeyboardNavigation = .enabled
        ListKeys.moveRows(in: modelRows)
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.opening.addHandler { [weak self] _, _ in self?.open() }
        flyout.opened.addHandler { [weak self] _, _ in self?.land() }
        flyout.closed.addHandler { [weak self] _, _ in self?.close() }
        content.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            self.take(args)
        }
    }

    func show(_ next: ComposerModelSlot?) {
        guard let next, !next.menu.isEmpty, next.menu.canChoose || next.apply == .providerOption else {
            if flyout.isOpen { try? flyout.hide() }
            return
        }
        guard next != slot else { return }
        if next.menu.effort?.currentValue != slot.menu.effort?.currentValue { forgetPending() }
        slot = next
        if flyout.isOpen { render() }
    }

    private var menu: ComposerModelMenu { slot.menu }
    private var showsModels: Bool {
        IntelligencePickerPage.shown(page, opensModelList: opening.atModels, hasEffort: menu.effort != nil) == .models
    }

    private func open() {
        opening = start()
        showsKeyboard = opening.byKeyboard
        page = nil
        forgetPending()
        if !isBuilt { build() }
        content.width = min(Self.width * TextScale.shared.value.ratio(13), Self.widest).rounded()
        render()
    }

    private func close() {
        growing?.cancel()
        growing = nil
        track.cancelDrag()
        forgetPending()
    }

    private func build() {
        isBuilt = true
        let name = Grid()
        name.columnSpacing = 8
        SidebarStyle.columns(name, [SidebarStyle.star, SidebarStyle.auto])
        name.children.append(modelName)
        let chevron = ComposerParts.glyph(ConversationStyle.Glyph.chevronRight, size: 9, color: WindowsTheme.tertiaryText)
        try? Grid.setColumn(chevron, 1)
        name.children.append(chevron)
        let modelRow = ComposerPickerParts.row(name) { [weak self] in self?.turn(to: .models) }
        try? AutomationProperties.setName(modelRow, L10n.string("Model"))
        self.modelRow = modelRow
        effortPage.children.append(modelRow)
        effortPage.children.append(effortLine)
        buildEffort()
        effortPage.children.append(effort)
        buildModels()
        notice.child = Self.resumeNotice()
        for part in [effortPage, modelPage, speed.view, notice] as [FrameworkElement] { content.children.append(part) }
        speed.onPick = { [weak self] id, value in self?.pick(value, id: id) }
        notice.background = WindowsTheme.subtleFill.brush
        notice.cornerRadius = ComposerParts.corners(7)
        notice.padding = Thickness(left: 8, top: 7, right: 8, bottom: 7)
        notice.margin = Thickness(left: -ComposerPickerParts.rowOutset, top: 4, right: -ComposerPickerParts.rowOutset, bottom: 0)
    }

    private func buildEffort() {
        let outset = ComposerPickerParts.sectionOutset
        effort.spacing = 7
        effort.margin = Thickness(left: -outset, top: 6, right: -outset, bottom: 6)
        let heading = Grid()
        heading.columnSpacing = 8
        SidebarStyle.columns(heading, [SidebarStyle.auto, SidebarStyle.star])
        heading.children.append(ComposerPickerParts.heading(L10n.string("Reasoning effort")))
        levelName.horizontalAlignment = .right
        try? AutomationProperties.setAccessibilityView(levelName, .raw)
        try? Grid.setColumn(levelName, 1)
        heading.children.append(levelName)
        effort.children.append(heading)
        for row in [trackRow, ends] {
            row.columnSpacing = 10
            SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        }
        try? Grid.setColumn(track.view, 1)
        trackRow.children.append(track.view)
        track.onPick = { [weak self] index in self?.pickLevel(at: index) }
        track.onDrag = { [weak self] index in self?.showLevelName(dragging: index) }
        effort.children.append(trackRow)
        for (words, side) in [("Faster", HorizontalAlignment.left), ("Smarter", .right)] {
            let end = ComposerParts.label(L10n.string(words), size: 11, color: WindowsTheme.tertiaryText, weight: 400)
            end.horizontalAlignment = side
            try? AutomationProperties.setAccessibilityView(end, .raw)
            try? Grid.setColumn(end, 1)
            ends.children.append(end)
        }
        effort.children.append(ends)
    }

    private func buildModels() {
        let head = StackPanel()
        head.orientation = .horizontal
        head.spacing = 7
        head.margin = Thickness(left: -9, top: 0, right: 0, bottom: 4)
        let back = Button()
        ComposerParts.styleFlat(back)
        back.width = 22
        back.height = 22
        back.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        back.content = ComposerParts.glyph(ConversationStyle.Glyph.chevronLeft, size: 10, color: WindowsTheme.text)
        try? AutomationProperties.setName(back, L10n.string("Back"))
        back.click.addHandler { [weak self] _, _ in self?.turn(to: .effort) }
        self.back = back
        head.children.append(back)
        head.children.append(ComposerPickerParts.heading(L10n.string("Model")))
        modelPage.children.append(head)
        let scroller = ScrollViewer()
        scroller.maxHeight = Self.listHeight
        scroller.margin = ComposerPickerParts.sides(-ComposerPickerParts.rowOutset - 6)
        modelRows.margin = ComposerPickerParts.sides(ComposerPickerParts.rowOutset + 6)
        scroller.content = modelRows
        modelPage.children.append(scroller)
    }

    private static func resumeNotice() -> Grid {
        let note = Grid()
        note.columnSpacing = 8
        SidebarStyle.columns(note, [SidebarStyle.auto, SidebarStyle.star])
        note.children.append(ComposerParts.glyph(ComposerParts.Glyph.pause, size: 12))
        let words = ConversationStyle.prose(L10n.string("Resume the task to change live settings."),
                                            size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
        try? Grid.setColumn(words, 1)
        note.children.append(words)
        return note
    }

    private func render() {
        guard isBuilt else { return }
        let hadFocus = heldPart, wasOnSpeed = speed.held != nil
        effortPage.visibility = showsModels ? .collapsed : .visible
        modelPage.visibility = showsModels ? .visible : .collapsed
        showEffort()
        showModels()
        speed.show(menu.speed, isEnabled: menu.canChoose)
        notice.visibility = menu.canChoose ? .collapsed : .visible
        guard let hadFocus else { return }
        let keepsFocus = wasOnSpeed ? speed.held.map { speed.view.visibility == .visible && $0.isEnabled } ?? false
            : ComposerPickerParts.hasFocus(hadFocus) && isShown(hadFocus)
        if !keepsFocus { land() }
    }

    private var heldPart: WinUI.Control? {
        let parts: [WinUI.Control?] = [modelRow, defaultButton?.button, track.slider, back, speed.held]
        return (parts.compactMap(\.self) + rows.values.map(\.button)).first(where: ComposerPickerParts.hasFocus)
    }

    private func isShown(_ part: WinUI.Control) -> Bool {
        guard part.isEnabled, part.visibility == .visible else { return false }
        if part == track.slider { return !showsModels && track.view.visibility == .visible }
        return (part == back || rows.values.contains { $0.button == part }) == showsModels
    }

    private func showEffort() {
        let model = menu.model.map(ProviderCapabilityAccessibility.selectedChoiceName(for:))
        modelName.text = model ?? ""
        modelRow?.visibility = model == nil ? .collapsed : .visible
        effortLine.visibility = model == nil ? .collapsed : .visible
        if let modelRow { try? AutomationProperties.setItemStatus(modelRow, model ?? "") }
        guard let selector = menu.effort else { return }
        let levels = ReasoningLevels(selector)
        showDefault(levels.defaultChoice)
        effort.opacity = menu.canChoose ? 1 : 0.6
        track.view.visibility = levels.choices.isEmpty ? .collapsed : .visible
        ends.visibility = levels.choices.count > 1 ? .visible : .collapsed
        track.show(count: levels.choices.count, selected: levels.index(of: shownEffort), name: name(of: shownEffort),
                   isEnabled: menu.canChoose)
        showLevelName(dragging: track.dragged)
    }

    private func showDefault(_ choice: ProviderCapabilityChoice?) {
        if choice != drawnDefault {
            drawnDefault = choice
            if defaultButton != nil { trackRow.children.removeAt(0) }
            defaultButton = choice.map { choice in
                ComposerPickerCapsule(choice, height: 22) { [weak self] in self?.pickEffort(choice.value) }
            }
            if let button = defaultButton?.button { trackRow.children.insertAt(0, button) }
        }
        let room = choice == nil ? GridLength(value: 0, gridUnitType: .pixel)
            : SidebarStyle.words(58, size: ConversationStyle.captionSize)
        for row in [trackRow, ends] {
            row.columnSpacing = choice == nil ? 0 : 10
            row.columnDefinitions.getAt(0)?.width = room
        }
    }

    private func showLevelName(dragging index: Int?) {
        guard let selector = menu.effort else { return }
        let levels = ReasoningLevels(selector)
        let shown = index ?? levels.index(of: shownEffort)
        levelName.text = shown.flatMap { levels.choices.indices.contains($0) ? levels.choices[$0].name : nil }
            ?? name(of: shownEffort)
        levelName.foreground = (levels.isHighest(shown) ? WindowsTheme.accentText : WindowsTheme.text).brush
        defaultButton?.show(isSelected: index == nil && drawnDefault?.value == shownEffort, isEnabled: menu.canChoose)
    }

    private func showModels() {
        guard showsModels else { return }
        let choices = menu.model?.choices ?? []
        back?.visibility = menu.effort == nil ? .collapsed : .visible
        if choices != drawnModels {
            drawnModels = choices
            rows = [:]
            modelRows.children.clear()
            places = choices.map { _ in
                let place = Border()
                SidebarStyle.least(ComposerPickerParts.rowHeight, of: place)
                modelRows.children.append(place)
                return place
            }
        }
        growRows()
        for index in rows.keys { showRow(index) }
    }

    private var chosenModel: Int? { drawnModels.firstIndex { $0.value == menu.model?.currentValue } }

    private func growRows() {
        growing?.cancel()
        growing = nil
        let wanted = ListRowSteps.nearest(to: chosenModel, of: drawnModels.count)
        for index in ListRowSteps.pass(wanted, made: Set(rows.keys), atOnce: Self.rowsAtOnce) { makeRow(index) }
        guard rows.count < drawnModels.count else { return }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            self.growRows()
        }
    }

    private func makeRow(_ index: Int) {
        guard drawnModels.indices.contains(index), rows[index] == nil else { return }
        let choice = drawnModels[index]
        let row = ComposerPickerRow(choice, number: index < NumberKeys.last ? index + 1 : nil) { [weak self] in
            self?.pickModel(choice.value)
        }
        rows[index] = row
        places[index].child = row.button
        showRow(index)
    }

    private func showRow(_ index: Int) {
        let isSelected = drawnModels[index].value == menu.model?.currentValue
        rows[index]?.show(isSelected: isSelected, isEnabled: menu.canChoose || isSelected)
    }

    private func makeRowsBesideKeyboard() {
        guard growing != nil, let held = rows.first(where: { ComposerPickerParts.hasFocus($0.value.button) })?.key else { return }
        makeRow(held - 1)
        makeRow(held + 1)
        try? content.updateLayout()
    }

    private var shownEffort: String { pending ?? menu.effort?.currentValue ?? "" }

    private func name(of value: String) -> String {
        menu.effort?.choices.first { $0.value == value }?.name ?? value
    }

    private func turn(to page: IntelligencePickerPage) {
        self.page = page
        track.cancelDrag()
        render()
        land()
    }

    private func land() {
        guard flyout.isOpen, !WindowKeyboard.waits(for: content, { [weak self] in self?.land() }) else { return }
        try? content.updateLayout()
        _ = try? firstPart?.focus(showsKeyboard ? .keyboard : .programmatic)
    }

    private var firstPart: WinUI.Control? {
        if showsModels {
            return (rows[chosenModel ?? 0] ?? rows[0])?.button ?? back
        }
        if menu.canChoose {
            if track.view.visibility == .visible { return track.slider }
            if let defaultButton { return defaultButton.button }
        }
        return modelRow
    }

    private func take(_ args: KeyRoutedEventArgs) {
        showsKeyboard = true
        if showsModels, let number = NumberKeys.number(args, in: .models), drawnModels.indices.contains(number - 1) {
            args.handled = true
            return pickModel(drawnModels[number - 1].value)
        }
        guard !ComposerKeys.isControlDown, !ComposerKeys.isAltDown else { return }
        switch args.key {
        case .left, .right:
            guard !showsModels, let selector = menu.effort, !speed.needsArrows else { return }
            args.handled = true
            track.showFocus(true)
            let offset = args.key == .left ? -1 : 1
            if let next = ReasoningLevels(selector).value(steppingFrom: shownEffort, by: offset) { pickEffort(next) }
        case .up, .down:
            makeRowsBesideKeyboard()
            guard ComposerPickerParts.hasFocus(track.slider) else { return }
            args.handled = true
            _ = try? (args.key == .up ? modelRow : speed.first)?.focus(.keyboard)
        case .enter:
            guard !(args.originalSource is Button) else { return }
            args.handled = true
            try? flyout.hide()
        default: break
        }
    }

    private func pick(_ value: String, id: String) {
        guard menu.canChoose else { return }
        onPick(id, value, slot.apply)
    }

    private func pickModel(_ value: String) {
        guard let model = menu.model, menu.canChoose || value == model.currentValue else { return }
        if value != model.currentValue { pick(value, id: model.id) }
        if menu.effort == nil { try? flyout.hide() } else { turn(to: .effort) }
    }

    private func pickLevel(at index: Int) {
        guard let levels = menu.effort.map(ReasoningLevels.init), levels.choices.indices.contains(index) else { return }
        pickEffort(levels.choices[index].value)
    }

    private func pickEffort(_ value: String) {
        guard let effort = menu.effort, menu.canChoose, value != shownEffort else { return }
        forgetPending()
        pending = value
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.answerTime)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.render()
        }
        render()
        pick(value, id: effort.id)
    }

    private func forgetPending() {
        waiting?.cancel()
        waiting = nil
        pending = nil
    }
}
