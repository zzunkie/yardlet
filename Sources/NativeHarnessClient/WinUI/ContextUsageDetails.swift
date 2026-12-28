import Foundation
import UWP
import WinUI

@MainActor
struct ContextUsageDetails {
    struct Compact {
        var title: String
        var isAvailable: Bool
        var reason: String
        var run: @MainActor () -> Void
    }

    private static let captionSize: Double = 12
    private static let categoryColors: [ThemeColor] = [
        ThemeColor(light: .rgb(0, 0.478, 1), dark: .rgb(0.039, 0.518, 1)),
        ThemeColor(light: .rgb(0.686, 0.322, 0.871), dark: .rgb(0.749, 0.353, 0.949)),
        ThemeColor(light: .rgb(0.188, 0.690, 0.780), dark: .rgb(0.251, 0.784, 0.878)),
        ThemeColor(light: .rgb(1, 0.584, 0), dark: .rgb(1, 0.624, 0.039)),
        ThemeColor(light: .rgb(1, 0.176, 0.333), dark: .rgb(1, 0.216, 0.373)),
        ThemeColor(light: .rgb(0.345, 0.337, 0.839), dark: .rgb(0.369, 0.361, 0.902)),
        ThemeColor(light: .rgb(0, 0.780, 0.745), dark: .rgb(0.388, 0.902, 0.886)),
        ThemeColor(light: .rgb(0.635, 0.518, 0.369), dark: .rgb(0.675, 0.557, 0.408))
    ]
    private static let other = ThemeColor(light: .gray(0.56), dark: .gray(0.56))
    private static let buffer = ThemeColor(light: .ink(0.22), dark: .paper(0.25))
    private static let deferred = ThemeColor(light: .ink(0.10), dark: .paper(0.11))

    let summary: ComposerContextSummary
    var usage: HarnessProtocolUsage?
    var breakdowns: [ComposerUsageBreakdown] = []
    var compact: Compact?
    var limit: ComposerContextLimitSlot?
    var chooseLimit: @MainActor (String) -> Void = { _ in }

    func element(onRun: @escaping @MainActor () -> Void = {}) -> StackPanel {
        let stack = StackPanel()
        stack.spacing = 10
        stack.children.append(heading)
        if let fraction = summary.fraction {
            stack.children.append(RailMeter.element(fraction, tint: ComposerParts.severityColor(summary.severity)))
        } else {
            stack.children.append(Self.note(L10n.string("Send a message to see context usage.")))
        }
        if !summary.legend.isEmpty { stack.children.append(breakdownCard) }
        let offersCompact = compact != nil && summary.offersCompact
        if summary.autoCompactHint != nil || offersCompact {
            stack.children.append(compactRow(offersCompact ? compact : nil, onRun: onRun))
        }
        if let limit { stack.children.append(limitRow(limit)) }
        for breakdown in breakdowns {
            stack.children.append(Self.divider())
            stack.children.append(Self.line(breakdown.title, breakdown.total.map(ComposerContextSummary.tokenText),
                                            tone: WindowsTheme.text, weight: 600))
            for count in breakdown.counts {
                stack.children.append(Self.line(count.label, ComposerContextSummary.tokenText(count.tokens)))
            }
            if let hit = breakdown.cacheHitFraction {
                stack.children.append(Self.line(L10n.string("Cache hit"), L10n.format("%.1f%% of input", hit * 100)))
            }
        }
        if let cost = usage?.totalCostUSD {
            if breakdowns.isEmpty { stack.children.append(Self.divider()) }
            stack.children.append(Self.line(L10n.string("Cost"), String(format: "$%.4f", cost)))
        }
        return stack
    }

    private var heading: UIElement {
        let words = ComposerParts.label(L10n.string("Context window"), size: 13, color: WindowsTheme.text, weight: 600)
        let numbers = summary.summaryText.map {
            ConversationStyle.steady(ComposerParts.label(
                $0, size: Self.captionSize, color: ComposerParts.severityColor(summary.severity)))
        }
        return Self.ends(words, numbers)
    }

    private var breakdownCard: UIElement {
        let segments = Grid()
        segments.height = 8
        segments.columnSpacing = 1
        var rest = 1.0
        for (index, segment) in summary.meter.enumerated() {
            let column = ColumnDefinition()
            column.width = GridLength(value: max(0, segment.fraction), gridUnitType: .star)
            segments.columnDefinitions.append(column)
            rest -= segment.fraction
            let bar = Border()
            bar.minWidth = 2
            bar.background = Self.color(segment.kind).brush
            try? Grid.setColumn(bar, Int32(index))
            segments.children.append(bar)
        }
        let free = ColumnDefinition()
        free.width = GridLength(value: max(0, rest), gridUnitType: .star)
        segments.columnDefinitions.append(free)
        let track = Border()
        track.background = WindowsTheme.selectedFill.brush
        track.cornerRadius = ConversationStyle.corners(3)
        track.child = segments

        let rows = StackPanel()
        rows.spacing = 4
        for row in summary.legend { rows.children.append(Self.legend(row)) }
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(track)
        stack.children.append(rows)
        let card = Border()
        card.background = WindowsTheme.subtleFill.brush
        card.cornerRadius = ConversationStyle.corners(8)
        card.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        card.child = stack
        return card
    }

    private static func legend(_ row: ComposerContextSummary.LegendRow) -> UIElement {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let mark = Border()
        mark.width = 8
        mark.height = 8
        mark.cornerRadius = ConversationStyle.corners(2)
        mark.verticalAlignment = .center
        if let fill = color(row.kind) {
            mark.background = fill.brush
        } else {
            mark.borderBrush = WindowsTheme.tertiaryText.brush
            mark.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        }
        let tone = row.kind == .deferred ? WindowsTheme.tertiaryText : WindowsTheme.secondaryText
        let share = ComposerParts.label(row.shareText, size: captionSize, color: WindowsTheme.tertiaryText, weight: 400)
        share.minWidth = 44
        share.textAlignment = .right
        ConversationStyle.steadyDigits(share)
        let words: [FrameworkElement] = [
            mark, ComposerParts.label(row.name, size: captionSize, color: tone, weight: 400),
            ConversationStyle.steady(ComposerParts.label(row.tokensText, size: captionSize, color: tone, weight: 400)), share
        ]
        for (index, element) in words.enumerated() {
            try? Grid.setColumn(element, Int32(index))
            line.children.append(element)
        }
        try? AutomationProperties.setName(line, "\(row.name) \(row.tokensText) \(row.shareText)")
        return line
    }

    private func compactRow(_ compact: Compact?, onRun: @escaping @MainActor () -> Void) -> UIElement {
        let hint = summary.autoCompactHint.map(Self.note) ?? Self.note("")
        hint.verticalAlignment = .center
        guard let compact else { return hint }
        let button = ConversationStyle.grayButton(compact.title) {
            onRun()
            compact.run()
        }
        button.isEnabled = compact.isAvailable
        let row = Self.ends(hint, button)
        if !compact.isAvailable { try? ToolTipService.setToolTip(row, compact.reason) }
        return row
    }

    private func limitRow(_ slot: ComposerContextLimitSlot) -> UIElement {
        let selector = slot.selector
        let current = selector.choices.first { $0.value == selector.currentValue }?.name ?? selector.currentValue
        let control = ComposerParts.control(title: current, chevron: true, name: selector.name)
        if let description = selector.description, !description.isEmpty {
            try? ToolTipService.setToolTip(control, description)
        }
        let menu = MenuFlyout()
        let choose = chooseLimit
        for choice in selector.choices {
            let item = RadioMenuFlyoutItem()
            item.text = choice.name
            item.groupName = selector.id
            item.isChecked = choice.value == selector.currentValue
            let value = choice.value
            item.click.addHandler { _, _ in if value != selector.currentValue { choose(value) } }
            menu.items.append(item)
        }
        control.flyout = menu
        control.margin = Thickness(left: -control.padding.left, top: 0, right: 0, bottom: 0)
        let name = ComposerParts.label(selector.name, size: Self.captionSize, weight: 400)
        let row = Self.ends(name, control)
        SettingsGroup.wrapControl(of: row, leastWords: HomeRows.width(name))
        let stack = StackPanel()
        stack.spacing = 4
        stack.children.append(row)
        if let note = slot.note { stack.children.append(Self.note(note)) }
        return stack
    }

    static func ends(_ leading: FrameworkElement, _ trailing: FrameworkElement?) -> Grid {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        leading.verticalAlignment = .center
        line.children.append(leading)
        if let trailing {
            trailing.verticalAlignment = .center
            try? Grid.setColumn(trailing, 1)
            line.children.append(trailing)
        }
        return line
    }

    static func line(_ label: String, _ value: String?, tone: ThemeColor = WindowsTheme.secondaryText,
                     weight: UInt16 = 400) -> Grid {
        ends(ComposerParts.label(label, size: captionSize, color: tone, weight: weight),
             value.map { ConversationStyle.steady(ComposerParts.label($0, size: captionSize, color: tone, weight: weight)) })
    }

    static func note(_ words: String) -> TextBlock {
        ConversationStyle.prose(words, size: captionSize, tone: .secondary, selectable: false)
    }

    static func divider() -> Border {
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.separator.brush
        return line
    }

    private static func color(_ kind: ComposerContextSummary.MeterSegment.Kind) -> ThemeColor {
        switch kind {
        case let .used(index): categoryColors[index % categoryColors.count]
        case .other: other
        case .buffer: buffer
        }
    }

    private static func color(_ kind: ComposerContextSummary.LegendRow.Kind) -> ThemeColor? {
        switch kind {
        case let .used(index): categoryColors[index % categoryColors.count]
        case .buffer: buffer
        case .free: nil
        case .deferred: deferred
        }
    }
}
