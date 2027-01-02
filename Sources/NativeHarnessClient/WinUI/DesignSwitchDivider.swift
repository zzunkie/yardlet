import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum DesignSwitchDivider {
    private static let gap: Double = 12
    private static let leastRule: Double = 12

    static func element(_ mark: HarnessSwitchMark, open: @escaping @MainActor () -> Void) -> Grid {
        let view = Grid()
        view.columnSpacing = gap
        view.margin = DesignParts.sides(0, 6, 0, 14)
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.star])
        let title = ConversationStyle.prose(mark.title, size: DesignParts.captionSize, tone: .secondary, selectable: false)
        title.verticalAlignment = .center
        let dot = DesignParts.words("·", size: DesignParts.captionSize, weight: 400)
        dot.foreground = WindowsTheme.secondaryText.brush
        try? AutomationProperties.setAccessibilityView(dot, .raw)
        let link = DesignParts.button(mark.link, as: .quiet, size: .mini) { PressOnce.act(open) }
        try? AutomationProperties.setHelpText(link, mark.title)
        let icon = HarnessIcon.element(for: mark.harness, size: 15)
        icon?.verticalAlignment = .center
        let names = ConversationStyle.row([icon, title].compactMap { $0 }, spacing: 7)
        names.verticalAlignment = .center
        names.horizontalAlignment = .center
        link.horizontalAlignment = .center
        let words = ConversationStyle.row([names, dot, link], spacing: 4)
        for (column, part) in [(0, DesignParts.rule()), (1, words), (2, DesignParts.rule())] as [(Int, FrameworkElement)] {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            view.children.append(part)
        }
        view.sizeChanged.addHandler { sender, change in
            guard let change, change.newSize.width != change.previousSize.width,
                  let words = (sender as? Grid)?.children.getAt(1) as? StackPanel else { return }
            fit(words, in: Double(change.newSize.width) - 2 * (gap + leastRule))
        }
        return view
    }

    private static func fit(_ words: StackPanel, in room: Double) {
        guard let names = words.children.getAt(0) as? StackPanel, let dot = words.children.getAt(1) as? TextBlock,
              let title = names.children.getAt(names.children.size - 1) as? TextBlock else { return }
        title.maxWidth = .infinity
        dot.visibility = .visible
        words.orientation = .horizontal
        try? words.measure(Size(width: .infinity, height: .infinity))
        guard Double(words.desiredSize.width) > room else { return }
        title.maxWidth = max(40, room - 22)
        dot.visibility = .collapsed
        words.orientation = .vertical
    }
}
