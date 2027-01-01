import Foundation
import UWP
import WinUI

@MainActor
final class ConnectServicePage {
    let view = ScrollViewer()
    private var first: Button?

    init(_ tab: SidebarTab, connect: @escaping @MainActor (String) -> Void) {
        let heading = DesignParts.words(tab.connectHeading, size: Double(DesignTypeMetrics.section))
        heading.foreground = WindowsTheme.text.brush
        try? AutomationProperties.setHeadingLevel(heading, .level1)
        let explanation = ConversationStyle.prose(tab.connectExplanation, size: Double(DesignTypeMetrics.body), tone: .secondary,
                                                  selectable: false)
        let rows = StackPanel()
        for (index, service) in ConnectableService.offered(for: tab).enumerated() {
            if index > 0 {
                let rule = DesignParts.rule()
                rule.margin = DesignParts.sides(Double(DesignSpaceMetrics.s16))
                rows.children.append(rule)
            }
            rows.children.append(row(service, connect))
        }
        let card = Border()
        card.background = DesignPartColors.card.brush
        card.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        card.margin = DesignParts.sides(0, Double(DesignSpaceMetrics.s12), 0, 0)
        card.child = rows
        let column = ConnectorSetupParts.column(spacing: Double(DesignSpaceMetrics.s8), [heading, explanation, card])
        column.maxWidth = 480
        column.margin = DesignParts.sides(Double(DesignSpaceMetrics.s24), Double(DesignSpaceMetrics.s48))
        view.content = column
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
    }

    func focus() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.focus() }) else { return }
        _ = try? first?.focus(.programmatic)
    }

    private func row(_ service: ConnectableService, _ connect: @escaping @MainActor (String) -> Void) -> Grid {
        let row = Grid(), id = service.presetID
        row.columnSpacing = 13
        row.minHeight = 60
        row.padding = DesignParts.sides(Double(DesignSpaceMetrics.s16), Double(DesignSpaceMetrics.s12))
        SidebarStyle.columns(row, [SidebarStyle.sign(22, size: 15), SidebarStyle.star, SidebarStyle.auto])
        let sign = DesignParts.sign(SidebarTabSigns.glyph(of: service), size: 15)
        sign.foreground = WindowsTheme.accent.brush
        sign.horizontalAlignment = .center
        try? AutomationProperties.setAccessibilityView(sign, .raw)
        let name = DesignParts.words(service.name, weight: 500)
        name.foreground = WindowsTheme.text.brush
        let detail = ConversationStyle.prose(service.detail, size: DesignParts.captionSize, tone: .secondary, selectable: false)
        let words = ConnectorSetupParts.column(spacing: 2, [name, detail])
        words.verticalAlignment = .center
        let button = DesignParts.button(L10n.string("Connect…"), size: .small) { connect(id) }
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, L10n.format("Connect %@", service.name))
        if first == nil { first = button }
        for (index, part) in ([sign, words, button] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(index))
            row.children.append(part)
        }
        return row
    }

    static func emptyList(for tab: SidebarTab) -> TextBlock {
        let words = ConversationStyle.prose(L10n.string(tab == .mail ? "No mail connected" : "No calendar connected"),
                                            size: DesignParts.captionSize, tone: .secondary, selectable: false)
        words.verticalAlignment = .top
        words.margin = DesignParts.sides(SidebarStyle.rowInset + 9, Double(DesignSpaceMetrics.s8))
        return words
    }
}
