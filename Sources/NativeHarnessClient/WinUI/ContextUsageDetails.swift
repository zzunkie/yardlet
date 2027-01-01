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
        for part in summaryParts { stack.children.append(part) }
        if let row = compactRow(onRun: onRun) { stack.children.append(row.row) }
        if let limit { stack.children.append(limitRow(limit).row) }
        for part in countParts { stack.children.append(part) }
        return stack
    }

    fileprivate var summaryParts: [UIElement] {
        var parts = [heading]
        if let fraction = summary.fraction {
            parts.append(RailMeter.element(fraction, tint: ComposerParts.severityColor(summary.severity)))
        } else {
            parts.append(Self.note(L10n.string("Send a message to see context usage.")))
        }
        if !summary.legend.isEmpty { parts.append(breakdownCard) }
        return parts
    }

    fileprivate var countParts: [UIElement] {
        var parts: [UIElement] = []
        for breakdown in breakdowns {
            parts.append(Self.divider())
            parts.append(Self.line(breakdown.title, breakdown.total.map(ComposerContextSummary.tokenText),
                                   tone: WindowsTheme.text, weight: 600))
            for count in breakdown.counts {
                parts.append(Self.line(count.label, ComposerContextSummary.tokenText(count.tokens)))
            }
            if let hit = breakdown.cacheHitFraction {
                parts.append(Self.line(L10n.string("Cache hit"), L10n.format("%.1f%% of input", hit * 100)))
            }
        }
        if let cost = usage?.totalCostUSD {
            if breakdowns.isEmpty { parts.append(Self.divider()) }
            parts.append(Self.line(L10n.string("Cost"), String(format: "$%.4f", cost)))
        }
        return parts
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

    fileprivate var compactTitle: String? { summary.offersCompact ? compact?.title : nil }

    fileprivate func compactRow(onRun: @escaping @MainActor () -> Void) -> (row: FrameworkElement, button: Button?)? {
        guard summary.autoCompactHint != nil || compactTitle != nil else { return nil }
        let hint = summary.autoCompactHint.map(Self.note) ?? Self.note("")
        hint.verticalAlignment = .center
        guard compactTitle != nil, let compact else { return (hint, nil) }
        let button = ConversationStyle.grayButton(compact.title) {
            onRun()
            compact.run()
        }
        let row = Self.ends(hint, button)
        offer(compact, button, in: row)
        return (row, button)
    }

    fileprivate func offer(_ compact: Compact, _ button: Button, in row: FrameworkElement) {
        button.isEnabled = compact.isAvailable
        HoverHint.show(compact.isAvailable ? nil : compact.reason, on: button, over: row)
    }

    fileprivate func limitRow(_ slot: ComposerContextLimitSlot,
                              onClose: @escaping @MainActor () -> Void = {}) -> (row: UIElement, control: Button) {
        let selector = slot.selector
        let current = selector.choices.first { $0.value == selector.currentValue }?.name ?? selector.currentValue
        let control = ComposerParts.control(title: current, chevron: true, name: selector.name)
        if let description = selector.description, !description.isEmpty {
            HoverHint.show(description, on: control)
        }
        let menu = DesignMenus.menu(of: .composer)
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
        menu.closed.addHandler { _, _ in Task { @MainActor in onClose() } }
        control.flyout = menu
        control.margin = Thickness(left: -control.padding.left, top: 0, right: 0, bottom: 0)
        let name = ComposerParts.label(selector.name, size: Self.captionSize, weight: 400)
        let row = Self.ends(name, control)
        SettingsGroup.wrapControl(of: row, leastWords: HomeRows.width(name))
        let stack = StackPanel()
        stack.spacing = 4
        stack.children.append(row)
        if let note = slot.note { stack.children.append(Self.note(note)) }
        return (stack, control)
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

@MainActor
final class ContextUsageRing {
    let button = Button()
    private let ring = ProgressRing()
    private let summary = StackPanel(), compact = Border(), limit = Border(), counts = StackPanel()
    private var details: ContextUsageDetails
    private var compactButton: Button?
    private var limitControl: Button?
    private var waiting: ContextUsageDetails?
    private var opened: Flyout?

    init(_ details: ContextUsageDetails) {
        self.details = details
        ComposerParts.styleFlat(button, radius: 12)
        button.width = 24
        button.height = 24
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.verticalAlignment = .center
        ring.isIndeterminate = false
        ring.minimum = 0
        ring.maximum = 100
        ring.minWidth = 0
        ring.minHeight = 0
        ring.width = 14
        ring.height = 14
        ring.background = ComposerParts.ringTrack.brush
        button.content = ring
        try? AutomationProperties.setName(button, L10n.string("Context window"))
        try? AutomationProperties.setHelpText(button, L10n.string("Show usage details"))

        let content = StackPanel()
        content.width = 291
        content.margin = Thickness(left: -3, top: -2, right: -3, bottom: -3)
        for panel in [content, summary, counts] { panel.spacing = 10 }
        for part in [summary, compact, limit, counts] as [FrameworkElement] { content.children.append(part) }
        let flyout = Flyout()
        flyout.opened.addHandler { [weak self] sender, _ in self?.opened = sender as? Flyout }
        flyout.closed.addHandler { [weak self] _, _ in self?.opened = nil }
        InterfaceFonts.shared.fill(flyout, with: content)
        button.flyout = flyout
        drawSummary()
        drawCompact()
        drawLimit()
        drawCounts()
    }

    func show(_ next: ContextUsageDetails) {
        let last = details
        details = next
        waiting = nil
        if last.summary != next.summary { drawSummary() }
        if last.summary.autoCompactHint != next.summary.autoCompactHint || last.compactTitle != next.compactTitle {
            drawCompact()
        } else if let compactButton, let offer = next.compact, let row = compact.child as? FrameworkElement {
            next.offer(offer, compactButton, in: row)
        }
        if last.breakdowns != next.breakdowns || last.usage?.totalCostUSD != next.usage?.totalCostUSD { drawCounts() }
        guard last.limit != next.limit else { return }
        guard limitControl?.flyout?.isOpen == true else { return drawLimit() }
        details.limit = last.limit
        waiting = next
    }

    private func takeWaiting() {
        guard let waiting else { return }
        details.limit = waiting.limit
        self.waiting = nil
        drawLimit()
    }

    private func drawSummary() {
        let words = details.summary
        ring.value = (words.fraction ?? 0) * 100
        ring.foreground = ComposerParts.severityColor(words.severity).brush
        try? AutomationProperties.setItemStatus(button, words.summaryText ?? L10n.string("Unavailable"))
        try? ToolTipService.setToolTip(button, words.help)
        summary.children.clear()
        for part in details.summaryParts { summary.children.append(part) }
    }

    private func drawCompact() {
        let state = compactButton?.focusState ?? .unfocused
        let next = details.compactRow { [weak self] in try? self?.opened?.hide() }
        compactButton = next?.button
        compact.child = next?.row
        compact.visibility = next == nil ? .collapsed : .visible
        guard state != .unfocused, let compactButton else { return }
        try? compact.updateLayout()
        WindowKeyboard.give(state, to: compactButton)
    }

    private func drawLimit() {
        let state = limitControl?.focusState ?? .unfocused
        let next = details.limit.map { details.limitRow($0) { [weak self] in self?.takeWaiting() } }
        limitControl = next?.control
        limit.child = next?.row
        limit.visibility = next == nil ? .collapsed : .visible
        guard state != .unfocused, let limitControl else { return }
        try? limit.updateLayout()
        WindowKeyboard.give(state, to: limitControl)
    }

    private func drawCounts() {
        let parts = details.countParts
        counts.children.clear()
        for part in parts { counts.children.append(part) }
        counts.visibility = parts.isEmpty ? .collapsed : .visible
    }
}
