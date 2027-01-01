import Foundation
import UWP
import WinUI

@MainActor
final class SidebarTabPart {
    private typealias Metrics = DesignSidebarMetrics

    let view = Grid()
    let button = Button()
    let tab: SidebarTab
    private let plate = Border()
    private let icon: FontIcon
    private let dot = Border()
    private let words: TextBlock
    private var shown: SidebarTabItem?
    private var side = Double(Metrics.tabSide)

    init(_ tab: SidebarTab) {
        self.tab = tab
        icon = DesignParts.sign(SidebarTabSigns.glyph(of: tab), size: Double(Metrics.tabIcon))
        words = DesignParts.words(tab.title)
        plate.background = DesignPartColors.lifted.brush
        plate.borderBrush = DesignPartColors.plateLine.brush
        plate.borderThickness = DesignParts.even(1)
        plate.isHitTestVisible = false
        plate.visibility = .collapsed
        ComposerParts.styleFlat(button, radius: Double(Metrics.tabRadius))
        DesignParts.ring(around: button)
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        button.content = content()
        try? AutomationProperties.setName(button, tab.title)
        try? AutomationProperties.setAutomationControlType(button, .tabItem)
        try? ToolTipService.setToolTip(button, tab.title)
        view.children.append(plate)
        view.children.append(button)
        fit()
    }

    private func content() -> StackPanel {
        let mark = Grid()
        mark.verticalAlignment = .center
        mark.children.append(icon)
        let rim = 1.5, side = Double(Metrics.tabDot) + 2 * rim
        dot.width = side
        dot.height = side
        dot.cornerRadius = ConversationStyle.corners(side / 2)
        dot.background = WindowsTheme.accent.brush
        dot.borderBrush = DesignPartColors.track.brush
        dot.borderThickness = DesignParts.even(rim)
        dot.horizontalAlignment = .right
        dot.verticalAlignment = .top
        dot.margin = DesignParts.sides(0, -2 - rim, -4 - rim, 0)
        dot.visibility = .collapsed
        mark.children.append(dot)
        words.visibility = .collapsed
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 6
        row.children.append(mark)
        row.children.append(words)
        return row
    }

    func fit() {
        let height = Self.height
        button.minHeight = height
        plate.cornerRadius = ConversationStyle.corners(height / 2)
        button.cornerRadius = ConversationStyle.corners(height / 2)
    }

    static var height: Double {
        TextScale.shared.value.height(Double(Metrics.tabHeight), holding: DesignParts.wordSize)
    }

    func show(_ item: SidebarTabItem, at index: Int, of count: Int) {
        try? AutomationProperties.setPositionInSet(button, Int32(index + 1))
        try? AutomationProperties.setSizeOfSet(button, Int32(count))
        guard item != shown else { return }
        shown = item
        plate.visibility = item.isSelected ? .visible : .collapsed
        words.visibility = item.isSelected ? .visible : .collapsed
        dot.visibility = item.isMarked ? .visible : .collapsed
        let color = (item.isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        icon.foreground = color
        words.foreground = color
        button.padding = DesignParts.sides(item.isSelected ? side : 0)
        let state = [item.isSelected ? "Selected" : nil, item.isMarked ? "Unread" : nil].compactMap { $0 }
        try? AutomationProperties.setItemStatus(button, state.map { L10n.string($0) }.joined(separator: ", "))
    }

    func hold(words width: Double, side: Double) {
        words.maxWidth = width
        self.side = side
        button.padding = DesignParts.sides(shown?.isSelected == true ? side : 0)
    }
}
