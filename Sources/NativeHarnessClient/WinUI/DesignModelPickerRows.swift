import Foundation
import UWP
import WinUI

@MainActor
final class DesignPickerRow {
    enum Look {
        case recent, harness, model

        var radius: Double { self == .recent ? 13 : 12 }
        var side: Double {
            switch self {
            case .harness: 10
            case .recent, .model: 12
            }
        }
        var isLifted: Bool { self != .model }
    }

    let place: Border
    let button = Button()
    private let look: Look
    private let title: TextBlock
    private let words = StackPanel()
    private let content = Grid()
    private var check: FontIcon?
    private var now: TextBlock?

    init(_ look: Look, _ name: String, icon: FrameworkElement? = nil, height: Double, in place: Border? = nil,
         action: @escaping @MainActor () -> Void) {
        self.look = look
        let place = place ?? Border()
        self.place = place
        title = DesignParts.words(name, weight: 500)
        title.foreground = WindowsTheme.text.brush
        content.columnSpacing = look == .recent ? 8 : 10
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if let icon {
            icon.verticalAlignment = .center
            content.children.append(icon)
        } else {
            title.margin = DesignParts.sides(-content.columnSpacing, 0, 0, 0)
        }
        try? Grid.setColumn(title, 1)
        content.children.append(title)
        ComposerParts.styleFlat(button, pointerOver: look == .recent ? WindowsTheme.selectedFill.brush : nil, radius: look.radius)
        DesignParts.ring(around: button)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalAlignment = .stretch
        button.padding = DesignParts.sides(look.side, 2)
        button.minHeight = height
        button.content = content
        place.cornerRadius = ConversationStyle.corners(look.radius)
        place.child = button
        try? AutomationProperties.setName(button, name)
        button.click.addHandler { _, _ in action() }
        draw()
    }

    var isSelected = false {
        didSet { if isSelected != oldValue { draw() } }
    }

    var isOffered = true {
        didSet {
            guard isOffered != oldValue else { return }
            button.allowFocusWhenDisabled = !isOffered
            button.isEnabled = isOffered
            title.foreground = (isOffered ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        }
    }

    var hasKeyboard: Bool { button.focusState != .unfocused }

    func showDetails(_ details: [(words: String, warns: Bool)]) {
        let isBare = words.parent == nil
        if details.isEmpty, isBare { return }
        if isBare {
            var index: UInt32 = 0
            if content.children.indexOf(title, &index) { content.children.removeAt(index) }
            words.margin = title.margin
            title.margin = DesignParts.even(0)
            words.spacing = look == .recent ? 1 : 2
            words.verticalAlignment = .center
            words.children.append(title)
            try? Grid.setColumn(words, 1)
            content.children.append(words)
        }
        while words.children.size > 1 { words.children.removeAtEnd() }
        for detail in details {
            let block = DesignParts.words(detail.words, size: DesignParts.captionSize, weight: 400)
            block.foreground = (detail.warns ? ComposerParts.orange : WindowsTheme.secondaryText).brush
            words.children.append(block)
        }
        try? AutomationProperties.setHelpText(button, details.map(\.words).joined(separator: ", "))
    }

    func showNow(_ isNow: Bool) {
        guard isNow != (now != nil) else { return }
        if let now {
            var index: UInt32 = 0
            if content.children.indexOf(now, &index) { content.children.removeAt(index) }
            self.now = nil
        } else {
            let block = DesignParts.words(L10n.string("Now"), size: DesignParts.captionSize, weight: 400)
            block.foreground = WindowsTheme.secondaryText.brush
            try? AutomationProperties.setAccessibilityView(block, .raw)
            try? Grid.setColumn(block, 2)
            content.children.append(block)
            now = block
        }
        tellState()
    }

    private func tellState() {
        let states = [isSelected ? L10n.string("Selected") : nil, now == nil ? nil : L10n.string("Now")]
        try? AutomationProperties.setItemStatus(button, states.compactMap(\.self).joined(separator: ", "))
    }

    func showKey(_ key: String) {
        let block = DesignParts.words(key, size: DesignParts.captionSize, weight: 400)
        block.foreground = WindowsTheme.secondaryText.brush
        try? AutomationProperties.setAccessibilityView(block, .raw)
        try? Grid.setColumn(block, 2)
        content.children.append(block)
        try? AutomationProperties.setAcceleratorKey(button, key)
    }

    func tellPosition(_ index: Int, of count: Int) {
        try? AutomationProperties.setPositionInSet(button, Int32(index + 1))
        try? AutomationProperties.setSizeOfSet(button, Int32(count))
    }

    private func draw() {
        let rest = look == .recent ? WindowsTheme.hoverFill : ConversationStyle.clear
        let chosen = look.isLifted ? DesignPartColors.lifted : WindowsTheme.selectedFill
        place.background = (isSelected ? chosen : rest).brush
        if look.isLifted {
            place.backgroundSizing = .outerBorderEdge
            place.borderThickness = DesignParts.even(Double(DesignPlateMetrics.border))
            place.borderBrush = (isSelected ? DesignPartColors.plateLine : ConversationStyle.clear).brush
        }
        title.fontWeight = UWP.FontWeight(weight: isSelected || look == .recent ? 500 : 400)
        button.tabIndex = isSelected ? 0 : 1
        tellState()
        if look == .model { showCheck() }
    }

    private func showCheck() {
        guard isSelected else {
            check?.visibility = .collapsed
            return
        }
        if let check {
            check.visibility = .visible
            return
        }
        let mark = DesignParts.sign(ConversationStyle.Glyph.check, size: 11.5)
        mark.foreground = WindowsTheme.text.brush
        try? Grid.setColumn(mark, 2)
        content.children.append(mark)
        check = mark
    }
}

@MainActor
final class DesignPickerModels {
    let view = StackPanel()
    var onChoose: @MainActor (String) -> Void = { _ in }
    private static let rowsAtOnce = 20
    private(set) var rows: [ModelPickerLayout.Row] = []
    private var made: [Int: DesignPickerRow] = [:]
    private var places: [Border] = []
    private var growing: Task<Void, Never>?

    init() {
        view.spacing = 2
        view.padding = DesignParts.even(8)
        view.tabFocusNavigation = .once
        try? AutomationProperties.setName(view, L10n.string("Model"))
    }

    var chosen: Int? { rows.firstIndex(where: \.isSelected) }
    var held: Int? { made.first { $0.value.hasKeyboard }?.key }

    @discardableResult
    func show(_ next: [ModelPickerLayout.Row]) -> Bool {
        guard next != rows else { return false }
        let isSame = next.map(Self.face) == rows.map(Self.face)
        rows = next
        guard !isSame else {
            for (index, row) in made { row.isSelected = rows[index].isSelected }
            return false
        }
        stop()
        made = [:]
        view.children.clear()
        places = rows.map { row in
            let place = Border()
            place.minHeight = Self.height(of: row)
            view.children.append(place)
            return place
        }
        grow()
        return true
    }

    func stop() {
        growing?.cancel()
        growing = nil
    }

    @discardableResult
    func focus(_ index: Int, _ state: FocusState) -> Bool {
        make(index)
        guard let row = made[index] else { return false }
        try? view.updateLayout()
        return (try? row.button.focus(state)) == true
    }

    private static func face(_ row: ModelPickerLayout.Row) -> [String?] { [row.value, row.name, row.detail] }

    private static func height(of row: ModelPickerLayout.Row) -> Double {
        Double(row.detail == nil ? DesignPickerMetrics.row : DesignPickerMetrics.detailRow)
    }

    private func grow() {
        growing = nil
        let wanted = ListRowSteps.nearest(to: chosen, of: rows.count)
        for index in ListRowSteps.pass(wanted, made: Set(made.keys), atOnce: Self.rowsAtOnce) { make(index) }
        guard made.count < rows.count else { return }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            self.grow()
        }
    }

    private func make(_ index: Int) {
        guard rows.indices.contains(index), made[index] == nil else { return }
        let model = rows[index]
        let row = DesignPickerRow(.model, model.name, height: Self.height(of: model), in: places[index]) { [weak self] in
            self?.onChoose(model.value)
        }
        if let detail = model.detail {
            row.showDetails([(detail, false)])
            HoverHint.show(detail, on: row.button)
        }
        row.isSelected = model.isSelected
        row.tellPosition(index, of: rows.count)
        made[index] = row
    }
}

@MainActor
final class DesignPickerHarnesses {
    let view = StackPanel()
    var onChoose: @MainActor (HarnessKind) -> Void = { _ in }
    private var shown: [ModelPickerLayout.HarnessRow] = []
    private var rows: [DesignPickerRow] = []
    private let manage: Button?

    init(manage action: (@MainActor () -> Void)?) {
        manage = action.map(Self.manageRow)
        view.spacing = 2
        view.padding = DesignParts.even(8)
        view.tabFocusNavigation = .once
        try? AutomationProperties.setName(view, L10n.string("Harness"))
        if let manage { view.children.append(manage) }
    }

    var count: Int { rows.count + (manage == nil ? 0 : 1) }
    var chosen: Int { shown.firstIndex(where: \.isSelected) ?? 0 }
    var held: Int? {
        rows.firstIndex(where: \.hasKeyboard) ?? (manage.map { $0.focusState != .unfocused } == true ? rows.count : nil)
    }

    func show(_ next: [ModelPickerLayout.HarnessRow]) {
        guard next != shown else { return }
        if next.map(\.harness) != shown.map(\.harness) { build(next) }
        shown = next
        for (row, harness) in zip(rows, next) {
            row.isSelected = harness.isSelected
            row.isOffered = harness.isEnabled
            row.showDetails(harness.note.map { [($0, harness.isEnabled)] } ?? harness.limits.map { ($0.text, $0.isWarning) })
            row.showNow(harness.isNow)
            row.button.minHeight = Double(harness.height)
        }
    }

    @discardableResult
    func focus(_ index: Int, _ state: FocusState) -> Bool {
        guard let button = rows.indices.contains(index) ? rows[index].button : manage else { return false }
        return (try? button.focus(state)) == true
    }

    private func build(_ next: [ModelPickerLayout.HarnessRow]) {
        for row in rows {
            var index: UInt32 = 0
            if view.children.indexOf(row.place, &index) { view.children.removeAt(index) }
        }
        rows = next.map { harness in
            let kind = harness.harness
            return DesignPickerRow(.harness, kind.displayName, icon: HarnessIcon.element(for: kind, size: 18),
                                   height: Double(harness.height)) { [weak self] in self?.onChoose(kind) }
        }
        for (index, row) in rows.enumerated() {
            view.children.insertAt(UInt32(index), row.place)
            row.tellPosition(index, of: rows.count)
        }
    }

    private static func manageRow(_ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button(), row = StackPanel(), sign = DesignParts.sign(ComposerParts.Glyph.plus)
        DesignParts.dress(button, as: .quiet)
        button.cornerRadius = ConversationStyle.corners(12)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .left
        button.minHeight = 34
        button.padding = DesignParts.sides(9, 1)
        button.tabIndex = 1
        row.orientation = .horizontal
        row.spacing = 10
        sign.width = TextScale.shared.value.room(18, holding: 12)
        row.children.append(sign)
        row.children.append(DesignParts.words(L10n.string("Manage harnesses"), weight: 400))
        button.content = row
        try? AutomationProperties.setName(button, L10n.string("Manage harnesses"))
        button.click.addHandler { _, _ in action() }
        return button
    }
}
