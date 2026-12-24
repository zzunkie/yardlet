import UWP
import WinUI

@MainActor
final class QuestionPreview {
    private static let optionsWidth: Double = 220
    private static let minimumWidth: Double = 280
    private static let spacing: Double = 12

    let view = Grid()
    private let options: StackPanel
    private let links: ConversationLinks
    private let frame = Border()
    private let first = ColumnDefinition()
    private let second = ColumnDefinition()
    private var isNarrow = false
    private var markdown: String??
    private var picked: Int?
    private var rowUnder: Int?

    static func isNarrow(_ width: Double) -> Bool { width < optionsWidth + spacing + minimumWidth }

    init(options: StackPanel, links: ConversationLinks) {
        self.options = options
        self.links = links
        frame.background = WindowsTheme.elevated.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        frame.verticalAlignment = .top
        try? AutomationProperties.setName(frame, L10n.string("Preview"))
        view.columnDefinitions.append(first)
        view.columnDefinitions.append(second)
        view.children.append(options)
        placeBeside()
        view.sizeChanged.addHandler { [weak self] _, change in
            guard let self, let change else { return }
            self.fit(Double(change.newSize.width))
        }
    }

    func show(_ next: String?, under picked: Int?) {
        if markdown != .some(next) {
            markdown = .some(next)
            frame.child = next.map { MarkdownView.element($0, links: links) } ?? Self.none()
        }
        self.picked = picked
        if isNarrow { placeUnder() }
    }

    private func fit(_ width: Double) {
        let isNarrow = Self.isNarrow(width)
        guard width > 0, isNarrow != self.isNarrow else { return }
        self.isNarrow = isNarrow
        if isNarrow {
            view.children.removeAtEnd()
            placeUnder()
        } else {
            leaveOptions()
            placeBeside()
        }
    }

    private func placeBeside() {
        first.width = GridLength(value: Self.optionsWidth, gridUnitType: .pixel)
        second.width = GridLength(value: 1, gridUnitType: .star)
        view.columnSpacing = Self.spacing
        try? Grid.setColumn(frame, 1)
        view.children.append(frame)
    }

    private func placeUnder() {
        first.width = GridLength(value: 1, gridUnitType: .star)
        second.width = GridLength(value: 0, gridUnitType: .pixel)
        view.columnSpacing = 0
        let row = (markdown ?? nil) == nil ? nil : picked
        guard row != rowUnder else { return }
        leaveOptions()
        guard let row else { return }
        options.children.insertAt(UInt32(row + 1), frame)
        rowUnder = row
    }

    private func leaveOptions() {
        guard let rowUnder else { return }
        options.children.removeAt(UInt32(rowUnder + 1))
        self.rowUnder = nil
    }

    private static func none() -> TextBlock {
        let none = ConversationStyle.text(L10n.string("No preview"), size: ConversationStyle.captionSize, tone: .tertiary)
        none.minHeight = 48
        none.horizontalAlignment = .center
        none.textAlignment = .center
        return none
    }
}
