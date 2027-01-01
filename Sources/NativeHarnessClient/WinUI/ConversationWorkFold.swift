import UWP
import WinUI

struct WorkFoldLines: Equatable {
    static let step = 30
    static let pass = 15

    private(set) var goal = step

    func end(made: Int, of count: Int, atMost pass: Int) -> Int { max(made, min(count, goal, made + pass)) }

    func hasMore(of count: Int) -> Bool { count > goal }

    func next(of count: Int) -> Int { min(Self.step, max(0, count - goal)) }

    func isFilling(made: Int, of count: Int) -> Bool { made < min(goal, count) }

    mutating func more() { goal += Self.step }

    mutating func reach(_ count: Int) { goal = max(goal, count) }

    mutating func follow(from old: Int, made: Int, to count: Int, isLive: Bool) {
        let grows = old > 0 && made == old && count > old && count - old <= Self.step
        if isLive || grows { reach(count) }
    }
}

@MainActor
final class ConversationWorkFold {
    struct Keyboard {
        var line: String?
        let state: FocusState
    }

    struct Head {
        let label: FrameworkElement
        let name: String
        var beside: FrameworkElement?
        var texts: FindableTexts?
        let paint: @MainActor (Bool) -> Void
    }

    private struct Cell {
        let item: ConversationItem
        let frame: Border?
        let toggle: ToggleButton?
        let output: CommandOutputBox
        let texts: FindableTexts
        let isLiveThought: Bool
    }

    let view = StackPanel()
    var texts: [FindableTexts] { [headTexts].compactMap(\.self) + (isOpen ? cells.map(\.texts) : []) }
    private(set) var headTexts: FindableTexts?
    var onToggle: @MainActor (Bool) -> Void = { _ in }
    var onLines: @MainActor (Int) -> Void = { _ in }
    var linesArrived: @MainActor () -> Void = {}
    private let look = ConversationStyle.look
    private let beside = Grid()
    private let steps = StackPanel()
    private let frame = Border()
    private lazy var toggle = ConversationStyle.disclosure(StackPanel(), name: "", isOpen: false) { [weak self] open in
        self?.toggled(open)
    }
    private var source: (any Equatable)?
    private var paint: @MainActor (Bool) -> Void = { _ in }
    private var opening: ConversationWorkDisclosure.Opening?
    private var isOpen = false
    private(set) var isLive = false
    private var hasTurned = false
    private var items: [ConversationItem] = []
    private var context: ConversationLineContext
    private var cells: [Cell] = []
    private var frames = 0
    private var lines = WorkFoldLines() {
        didSet { if lines != oldValue { onLines(lines.goal) } }
    }
    private var showsMore = false
    private var filling: Task<Void, Never>?
    private lazy var more = ShowMoreButton { [weak self] in self?.showMore() }
    private var notes: ConversationLiveNotes?
    private var liveThought: String?

    init(context: ConversationLineContext) {
        self.context = context
        let header = Grid()
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            header.columnDefinitions.append(column)
        }
        header.children.append(toggle)
        beside.verticalAlignment = .top
        try? Grid.setColumn(beside, 1)
        header.children.append(beside)
        ScreenReader.gather(steps)
        frame.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
        if look.isDesign { standOnRule() } else { standInBox() }
        view.spacing = 6
        view.children.append(header)
        view.children.append(frame)
    }

    func shows(_ items: [ConversationItem], opening: ConversationWorkDisclosure.Opening) -> Bool {
        source != nil && !hasTurned && self.opening == opening && self.items == items
    }

    func show<Source: Equatable>(_ items: [ConversationItem], context: ConversationLineContext, source: Source,
                                 opening: ConversationWorkDisclosure.Opening, choice: Bool?, head: () -> Head) {
        if isOpen { lines.follow(from: self.items.count, made: cells.count, to: items.count, isLive: isLive) }
        self.items = items
        self.context = context
        if hasTurned || self.opening != opening {
            isOpen = opening.startsOpen(choice) || (hasTurned && isOpen)
            self.opening = opening
            hasTurned = false
            toggle.isChecked = isOpen
        }
        if isOpen, isLive { lines.reach(items.count) }
        if self.source as? Source != source {
            self.source = source
            let head = head()
            toggle.content = head.label
            try? AutomationProperties.setName(toggle, head.name)
            beside.children.clear()
            if let element = head.beside { beside.children.append(element) }
            paint = head.paint
            headTexts = head.texts
        }
        apply()
    }

    func stand(as live: ConversationLiveWork?) {
        if isLive != (live != nil) {
            isLive = live != nil
            hasTurned = source != nil
            raise()
        }
        liveThought = live?.thoughtID
        if live != nil, notes == nil { notes = makeNotes() }
        notes?.show(live)
    }

    private func standInBox() {
        steps.padding = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        frame.cornerRadius = ConversationStyle.corners(10)
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.borderBrush = WindowsTheme.separator.brush
        raise()
        steps.margin = Thickness(left: -1, top: -1, right: -1, bottom: -1)
        frame.child = steps
    }

    private func standOnRule() {
        let rule = Border()
        rule.width = 1
        rule.horizontalAlignment = .left
        rule.background = WindowsTheme.separator.brush
        rule.margin = Thickness(left: look.ruleLeading, top: look.ruleInset, right: 0, bottom: look.ruleInset)
        steps.margin = Thickness(left: look.workLeading, top: 0, right: 0, bottom: 0)
        let opened = Grid()
        opened.children.append(rule)
        opened.children.append(steps)
        frame.child = opened
    }

    private func raise() {
        guard !look.isDesign else { return }
        frame.background = isLive ? nil : WindowsTheme.elevated.brush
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

    var itemIDs: [String] { items.map(\.id) }

    func texts(of itemID: String) -> FindableTexts? { cells.first { $0.item.id == itemID }?.texts }

    var keyboard: Keyboard? {
        let head = toggle.focusState
        if head != .unfocused || !isOpen { return head == .unfocused ? nil : Keyboard(state: head) }
        for cell in cells {
            if let state = cell.toggle?.focusState, state != .unfocused { return Keyboard(line: cell.item.id, state: state) }
        }
        return nil
    }

    func take(_ keyboard: Keyboard) {
        let line = isOpen ? keyboard.line.flatMap { id in cells.first { $0.item.id == id }?.toggle } : nil
        try? view.updateLayout()
        (line ?? toggle).focusInPlace(keyboard.state)
    }

    func reach(_ count: Int) { lines.reach(count) }

    func reveal(where isWanted: (ConversationItem) -> Bool) {
        guard isOpen, let index = items.firstIndex(where: isWanted), index >= cells.count else { return }
        lines.reach(index + 1)
        draw()
    }

    private func showMore() {
        let made = cells.count, hasKeyboard = KeptKeyboard.pressed(more.view)
        lines.more()
        draw()
        linesArrived()
        guard hasKeyboard, !showsMore, let toggle = cells.dropFirst(made).lazy.compactMap(\.toggle).first else { return }
        try? view.updateLayout()
        toggle.focusInPlace(.keyboard)
    }

    private func toggled(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if isLive { lines.reach(items.count) }
        onToggle(open)
        apply()
    }

    private func apply() {
        paint(isOpen)
        notes?.paint(isOpen: isOpen)
        if isOpen { draw() }
        frame.visibility = isOpen ? .visible : .collapsed
    }

    private func draw(atMost pass: Int = WorkFoldLines.step) {
        let made = cells.count
        var kept = 0
        while kept < min(cells.count, items.count), cells[kept].item.id == items[kept].id, update(kept) { kept += 1 }
        while cells.count > kept {
            if cells.removeLast().frame != nil {
                frames -= 1
                steps.children.removeAt(UInt32(frames))
            }
        }
        for item in items[kept..<lines.end(made: kept, of: items.count, atMost: max(pass, made - kept))] {
            let next = make(item)
            let cell = next.line.map { line in
                let cell = frame(line, isFirst: frames == 0)
                steps.children.insertAt(UInt32(frames), cell)
                frames += 1
                return cell
            }
            cells.append(Cell(item: item, frame: cell, toggle: next.toggle, output: next.output, texts: next.texts,
                              isLiveThought: item.id == liveThought))
        }
        let hasMore = lines.hasMore(of: items.count)
        if hasMore { more.show(lines.next(of: items.count)) }
        if hasMore != showsMore {
            showsMore = hasMore
            if hasMore { steps.children.append(moreFrame) } else { steps.children.removeAtEnd() }
        }
        if lines.isFilling(made: cells.count, of: items.count) { fillSoon() }
    }

    private lazy var moreFrame = frame(more.view, isFirst: false)

    private func frame(_ line: UIElement, isFirst: Bool) -> Border {
        let cell = Border()
        cell.padding = Thickness(left: look.cellSide, top: 2, right: look.cellSide, bottom: 2)
        cell.borderBrush = WindowsTheme.separator.brush
        cell.borderThickness = Thickness(left: 0, top: isFirst || !look.showsLineRules ? 0 : 1, right: 0, bottom: 0)
        cell.child = line
        return cell
    }

    private func fillSoon() {
        guard filling == nil else { return }
        filling = Task { @MainActor [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(8)) } while self?.fill() == true
            self?.filling = nil
        }
    }

    private func fill() -> Bool {
        guard isOpen, lines.isFilling(made: cells.count, of: items.count) else { return false }
        draw(atMost: WorkFoldLines.pass)
        linesArrived()
        return lines.isFilling(made: cells.count, of: items.count)
    }

    private func update(_ index: Int) -> Bool {
        let cell = cells[index], item = items[index], isLiveThought = item.id == liveThought
        if cell.isLiveThought == isLiveThought {
            guard cell.item != item else { return true }
            if cell.item.differsOnlyInOutput(from: item) {
                cell.output.show(item)
                cells[index] = Cell(item: item, frame: cell.frame, toggle: cell.toggle, output: cell.output, texts: cell.texts,
                                    isLiveThought: isLiveThought)
                return true
            }
        }
        let next = make(item, texts: cell.texts.renewed())
        switch (cell.frame, next.line) {
        case let (frame?, line?):
            let focus = cell.toggle?.focusState ?? .unfocused
            frame.child = line
            if focus != .unfocused, let toggle = next.toggle {
                try? frame.updateLayout()
                toggle.focusInPlace(focus)
            }
        case (nil, nil): break
        default: return false
        }
        cells[index] = Cell(item: item, frame: cell.frame, toggle: next.toggle, output: next.output, texts: next.texts,
                            isLiveThought: isLiveThought)
        return true
    }

    private func make(_ item: ConversationItem, texts: FindableTexts = FindableTexts())
        -> (line: UIElement?, toggle: ToggleButton?, output: CommandOutputBox, texts: FindableTexts) {
        let output = CommandOutputBox(item), made = MadeToggle()
        var context = context
        context.output = output
        context.made = made
        context.texts = texts
        context.isLiveThought = item.id == liveThought
        let line = ConversationWorkLines.line(for: item, context: context)
        let toggle = made.toggle
        made.toggle = nil
        return (line, toggle, output, texts)
    }

    @MainActor
    final class MadeToggle {
        var toggle: ToggleButton?
    }
}
