import UWP
import WinUI

@MainActor
final class ConversationWorkFold {
    struct Head {
        let label: FrameworkElement
        let name: String
        var beside: FrameworkElement?
        let paint: @MainActor (Bool) -> Void
    }

    private struct Cell {
        let item: ConversationItem
        let frame: Border?
        let toggle: ToggleButton?
        let output: CommandOutputBox
    }

    let view = StackPanel()
    var onToggle: @MainActor (Bool) -> Void = { _ in }
    private let beside = Grid()
    private let steps = StackPanel()
    private let frame = Border()
    private lazy var toggle = ConversationStyle.disclosure(StackPanel(), name: "", isOpen: false) { [weak self] open in
        self?.toggled(open)
    }
    private var source: (any Equatable)?
    private var paint: @MainActor (Bool) -> Void = { _ in }
    private var opensItself: Bool?
    private var isOpen = false
    private var items: [ConversationItem] = []
    private var context: ConversationLineContext
    private var cells: [Cell] = []
    private var notes: ConversationLiveNotes?
    private var liveThought: String?

    init(context: ConversationLineContext, spacing: Double, inset: Double) {
        self.context = context
        let header = Grid()
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            header.columnDefinitions.append(column)
        }
        header.horizontalAlignment = .left
        header.children.append(toggle)
        beside.verticalAlignment = .top
        try? Grid.setColumn(beside, 1)
        header.children.append(beside)
        steps.padding = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        frame.cornerRadius = ConversationStyle.corners(10)
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.margin = Thickness(left: inset, top: 0, right: 0, bottom: 4 + inset)
        frame.child = steps
        view.spacing = spacing
        view.children.append(header)
        view.children.append(frame)
    }

    func shows(_ items: [ConversationItem], opensItself: Bool) -> Bool {
        source != nil && self.opensItself == opensItself && self.items == items
    }

    func show<Source: Equatable>(_ items: [ConversationItem], context: ConversationLineContext, source: Source,
                                 opensItself: Bool, startsOpen: Bool, head: () -> Head) {
        self.items = items
        self.context = context
        if self.opensItself != opensItself {
            self.opensItself = opensItself
            isOpen = startsOpen
            toggle.isChecked = startsOpen
        }
        if self.source as? Source != source {
            self.source = source
            let head = head()
            toggle.content = head.label
            try? AutomationProperties.setName(toggle, head.name)
            beside.children.clear()
            if let element = head.beside { beside.children.append(element) }
            paint = head.paint
        }
        apply()
    }

    func surround(with live: ConversationLiveWork) {
        liveThought = live.thoughtID
        let notes = notes ?? makeNotes()
        self.notes = notes
        notes.show(live)
    }

    private func makeNotes() -> ConversationLiveNotes {
        let notes = ConversationLiveNotes { [weak self] in
            self?.toggle.isChecked = true
            _ = try? self?.toggle.focus(.programmatic)
        }
        view.children.insertAt(0, notes.summary)
        view.children.insertAt(2, notes.thought)
        return notes
    }

    private func toggled(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        onToggle(open)
        apply()
    }

    private func apply() {
        paint(isOpen)
        notes?.paint(isOpen: isOpen)
        if isOpen { draw() }
        frame.visibility = isOpen ? .visible : .collapsed
    }

    private func draw() {
        var kept = 0
        while kept < min(cells.count, items.count), cells[kept].item.id == items[kept].id, update(kept) { kept += 1 }
        while cells.count > kept {
            if cells.removeLast().frame != nil { steps.children.removeAtEnd() }
        }
        for item in items[kept...] {
            let next = make(item)
            let cell = next.line.map { line in
                let cell = Border()
                cell.padding = Thickness(left: 8, top: 2, right: 8, bottom: 2)
                cell.borderBrush = WindowsTheme.separator.brush
                cell.borderThickness = Thickness(left: 0, top: steps.children.size > 0 ? 1 : 0, right: 0, bottom: 0)
                cell.child = line
                steps.children.append(cell)
                return cell
            }
            cells.append(Cell(item: item, frame: cell, toggle: next.toggle, output: next.output))
        }
    }

    private func update(_ index: Int) -> Bool {
        let cell = cells[index], item = items[index]
        guard cell.item != item else { return true }
        if cell.item.differsOnlyInOutput(from: item) {
            cell.output.show(item)
            cells[index] = Cell(item: item, frame: cell.frame, toggle: cell.toggle, output: cell.output)
            return true
        }
        let next = make(item)
        switch (cell.frame, next.line) {
        case let (frame?, line?):
            let focus = cell.toggle?.focusState ?? .unfocused
            frame.child = line
            if focus != .unfocused, let toggle = next.toggle {
                try? frame.updateLayout()
                Self.giveBack(focus, to: toggle)
            }
        case (nil, nil): break
        default: return false
        }
        cells[index] = Cell(item: item, frame: cell.frame, toggle: next.toggle, output: next.output)
        return true
    }

    private static func giveBack(_ focus: FocusState, to toggle: ToggleButton) {
        let still = toggle.bringIntoViewRequested.addHandler { _, args in args?.handled = true }
        _ = try? toggle.focus(focus)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            still.dispose()
        }
    }

    private func make(_ item: ConversationItem) -> (line: UIElement?, toggle: ToggleButton?, output: CommandOutputBox) {
        let output = CommandOutputBox(item), made = MadeToggle()
        var context = context
        context.output = output
        context.made = made
        context.isLiveThought = item.id == liveThought
        let line = ConversationWorkLines.line(for: item, context: context)
        let toggle = made.toggle
        made.toggle = nil
        return (line, toggle, output)
    }

    @MainActor
    final class MadeToggle {
        var toggle: ToggleButton?
    }
}
