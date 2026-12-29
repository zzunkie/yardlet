import Foundation
import UWP
import WinUI

@MainActor
final class ConversationTurnMarks {
    struct Mark: Equatable {
        let id: String
        let status: String

        init(_ turn: ConversationTurn) {
            id = turn.id
            status = turn.status.words
        }
    }

    let view = Grid()
    var onChoose: @MainActor (String) -> Void = { _ in }
    var onMore: @MainActor () -> Void = {}
    private let more: Button
    private let scroller = ScrollViewer()
    private let column = StackPanel()
    private var marks: [Mark] = []
    private var buttons: [Button] = []
    private var focused: String?
    static let width: Double = 24
    private static let markHeight: Double = 11

    init() {
        more = ComposerParts.iconButton("\u{E70E}", name: L10n.string("Load more history"), size: 7,
                                        foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        more.width = Self.width
        more.height = 20
        more.click.addHandler { [weak self] _, _ in self?.onMore() }
        view.width = Self.width
        view.horizontalAlignment = .left
        view.padding = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        view.rowSpacing = 4
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(more)
        scroller.verticalScrollBarVisibility = .hidden
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = false
        scroller.content = column
        try? Grid.setRow(scroller, 1)
        view.children.append(scroller)
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .up || args.key == .down,
                  let id = CodexTimelineNavigation.targetID(turnIDs: self.marks.map(\.id), focusedID: self.focused,
                                                            offset: args.key == .up ? -1 : 1) else { return }
            args.handled = true
            self.choose(id)
            if let index = self.marks.firstIndex(where: { $0.id == id }) { _ = try? self.buttons[index].focus(.keyboard) }
        }
        view.visibility = .collapsed
    }

    func show(_ next: [Mark], hasMore: Bool) {
        let isShown = next.count > 1 || (hasMore && !next.isEmpty)
        view.visibility = isShown ? .visible : .collapsed
        more.visibility = hasMore ? .visible : .collapsed
        guard isShown, next != marks else { return }
        let moved = next.map(\.id) != marks.map(\.id)
        marks = next
        while buttons.count > next.count {
            buttons.removeLast()
            column.children.removeAtEnd()
        }
        while buttons.count < next.count { add() }
        for index in next.indices {
            try? AutomationProperties.setName(buttons[index], L10n.format("Turn %lld of %lld", Int64(index + 1), Int64(next.count)))
        }
        tellStatus()
        if moved { drawFocus() }
    }

    private var current: Int? { CodexTimelineNavigation.focusedIndex(turnIDs: marks.map(\.id), focusedID: focused) }

    private func tellStatus() {
        for (index, mark) in marks.enumerated() {
            let words = index == current ? [L10n.string("Selected"), mark.status] : [mark.status]
            try? AutomationProperties.setItemStatus(buttons[index], words.filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }

    func focus(on turnID: String?) {
        guard turnID != focused else { return }
        focused = turnID
        tellStatus()
        drawFocus()
    }

    private func add() {
        let index = buttons.count
        let button = Button()
        ComposerParts.styleFlat(button, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear)
        button.width = Self.width
        button.height = Self.markHeight
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let line = Border()
        line.horizontalAlignment = .center
        line.verticalAlignment = .center
        button.content = line
        button.click.addHandler { [weak self] _, _ in
            guard let self, self.marks.indices.contains(index) else { return }
            self.choose(self.marks[index].id)
        }
        buttons.append(button)
        column.children.append(button)
    }

    private func choose(_ id: String) {
        focus(on: id)
        onChoose(id)
    }

    private func drawFocus() {
        let current = current
        for (index, button) in buttons.enumerated() {
            let isFocused = index == current
            button.isTabStop = isFocused
            guard let line = button.content as? Border else { continue }
            line.width = isFocused ? 7 : 5
            line.height = isFocused ? 2 : 1
            line.cornerRadius = ConversationStyle.corners(1)
            line.background = (isFocused ? Self.focusedColor : Self.restingColor).brush
        }
        guard let current else { return }
        let height = Double(marks.count) * Self.markHeight
        if height > scroller.viewportHeight, abs(height - scroller.extentHeight) > 1 { try? scroller.updateLayout() }
        let middle = (Double(current) + 0.5) * Self.markHeight - scroller.viewportHeight / 2
        if scroller.scrollableHeight > 0 || marks.count > 20 { _ = try? scroller.changeView(nil, max(0, middle), nil, true) }
    }

    private static let focusedColor = ThemeColor(light: .ink(0.72), dark: .paper(0.72))
    private static let restingColor = ThemeColor(light: .ink(0.25), dark: .paper(0.25))
}
