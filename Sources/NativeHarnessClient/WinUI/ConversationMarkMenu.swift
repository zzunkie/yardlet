import Foundation
import UWP
import WinUI

@MainActor
final class ConversationMarkMenu {
    struct Content {
        var marks: [ConversationMark]
        var active: Int?
        var choice: Int?
        var hasMore: Bool
    }

    var view: Grid { panel.view }
    var onPick: @MainActor (Int) -> Void = { _ in }
    var onMore: @MainActor () -> Void = {}
    private let senders: @MainActor () -> TaskMessageSenderLookup?
    private let panel: DesignPanel
    private let scroller = ScrollViewer()
    private let area = Grid()
    private var rows: [Row] = []
    private var content = Content(marks: [], active: nil, choice: nil, hasMore: false)
    private var places = ConversationMarkRows()
    private var before = ConversationMarkRows()
    private var viewport: Double = 0
    private static let radius: Double = 18

    init(senders: @escaping @MainActor () -> TaskMessageSenderLookup?) {
        self.senders = senders
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = false
        scroller.content = area
        panel = DesignPanel(.surface, scroller, radius: Self.radius)
        panel.view.verticalAlignment = .center
        try? AutomationProperties.setName(scroller, L10n.string("Messages in this conversation"))
        scroller.viewChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.draw(from: self.scroller.verticalOffset)
        }
    }

    static func rowHeight(_ scale: WindowsTextScale) -> Double {
        scale.height(Double(DesignMessageMarkMetrics.row), holding: Double(DesignTypeMetrics.control), around: 8)
    }

    func title(of index: Int) -> String? {
        if index == ConversationMarkKeyboard.more { return L10n.string("Load more history") }
        return content.marks.indices.contains(index) ? title(of: content.marks[index]) : nil
    }

    func fit(width: Double, height: Double, of next: ConversationMarkRows) {
        before = places
        places = next
        area.height = next.height
        view.width = width
        viewport = min(height, places.height + 2 * DesignPanel.Kind.surface.border)
        view.height = viewport
    }

    func show(_ next: Content, added: Int, centers: Bool) {
        let offset = scroller.verticalOffset
        content = next
        for row in rows { row.place = nil }
        if centers || next.choice == ConversationMarkKeyboard.more {
            reveal(next.choice ?? next.active)
        } else {
            let grown = added > 0 ? Double(added + places.place(of: 0) - before.place(of: 0)) * places.rowHeight : 0
            go(to: max(0, offset + grown))
        }
    }

    func mark(active: Int?, choice: Int?) {
        let moved = choice != content.choice
        content.active = active
        content.choice = choice
        for row in rows { dress(row) }
        if moved, let choice { reveal(choice) }
    }

    private func reveal(_ index: Int?) {
        go(to: index.map { places.offset(centering: $0, viewport: viewport) } ?? scroller.verticalOffset)
    }

    private func go(to offset: Double) {
        try? scroller.updateLayout()
        _ = try? scroller.changeView(nil, offset, nil, true)
        draw(from: offset)
    }

    private func draw(from offset: Double) {
        let drawn = places.drawn(from: offset, viewport: viewport)
        while rows.count < drawn.count { add() }
        let free = rows.filter { $0.place.map { !drawn.contains($0) } ?? true }
        let shown = Set(rows.compactMap(\.place))
        var spare = free.makeIterator()
        for place in drawn where !shown.contains(place) {
            guard let row = spare.next() else { break }
            fill(row, at: place)
        }
        while let row = spare.next() {
            row.place = nil
            row.button.visibility = .collapsed
        }
    }

    private func add() {
        let row = Row()
        row.onPress = { [weak self] place in
            guard let self else { return }
            let index = self.places.index(at: place)
            if index < 0 { self.onMore() } else { self.onPick(index) }
        }
        rows.append(row)
        area.children.append(row.button)
    }

    private func fill(_ row: Row, at place: Int) {
        row.place = place
        row.button.height = places.rowHeight
        row.button.margin = Thickness(left: ConversationMarkRows.inset, top: places.top(of: place),
                                      right: ConversationMarkRows.inset, bottom: 0)
        row.button.visibility = .visible
        let index = places.index(at: place)
        let title = title(of: index) ?? ""
        row.words.text = title
        row.words.foreground = (index < 0 ? WindowsTheme.secondaryText : WindowsTheme.text).brush
        row.leading.child = index < 0 ? ComposerParts.glyph("\u{E70E}", size: 10) : leading(content.marks[index])
        try? AutomationProperties.setName(row.button, title)
        try? AutomationProperties.setPositionInSet(row.button, Int32(place + 1))
        try? AutomationProperties.setSizeOfSet(row.button, Int32(places.total))
        dress(row)
    }

    private func dress(_ row: Row) {
        guard let place = row.place else { return }
        let index = places.index(at: place)
        let isActive = index == content.active
        let fill = isActive ? WindowsTheme.selectedFill.brush
            : index == content.choice ? WindowsTheme.hoverFill.brush : ComposerParts.clear
        row.fill.background = fill
        row.words.fontWeight = UWP.FontWeight(weight: isActive ? 600 : 400)
        try? AutomationProperties.setItemStatus(row.button, isActive ? L10n.string("Selected") : "")
    }

    private func title(of mark: ConversationMark) -> String {
        guard let message = mark.sender else { return mark.title }
        return sender(of: message).name + ": " + mark.title
    }

    private func sender(of message: TaskMessage) -> TaskMessageSender {
        senders()?.sender(of: message, canOpen: false)
            ?? TaskMessageSender.resolve(message, receiver: .init(), peer: nil, canOpen: false)
    }

    private func leading(_ mark: ConversationMark) -> UIElement? {
        switch mark.kind {
        case .task: mark.sender.map { TaskMessageView.face(sender(of: $0), size: 15) }
        case .scheduled: ConversationStyle.icon(ConversationStyle.Glyph.clock, size: 11)
        case .person: nil
        }
    }

    @MainActor
    private final class Row {
        let button = Button()
        let fill = Border()
        let leading = Border()
        let words = ComposerParts.label("", size: Double(DesignTypeMetrics.control), color: WindowsTheme.text, weight: 400)
        var place: Int?
        var onPress: @MainActor (Int) -> Void = { _ in }

        init() {
            let radius = Double(DesignRadiusMetrics.row)
            let line = Grid()
            line.columnSpacing = 9
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            SidebarStyle.leastSquare(16, of: leading)
            try? AutomationProperties.setAccessibilityView(leading, .raw)
            line.children.append(leading)
            words.textReadingOrder = .detectFromContent
            try? Grid.setColumn(words, 1)
            line.children.append(words)
            fill.cornerRadius = ConversationStyle.corners(radius)
            fill.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
            fill.child = line
            ComposerParts.styleFlat(button, radius: radius)
            button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            button.horizontalAlignment = .stretch
            button.horizontalContentAlignment = .stretch
            button.verticalContentAlignment = .stretch
            button.verticalAlignment = .top
            button.isTabStop = false
            button.allowFocusOnInteraction = false
            button.content = fill
            button.click.addHandler { [weak self] _, _ in
                if let self, let place = self.place { self.onPress(place) }
            }
        }
    }
}
