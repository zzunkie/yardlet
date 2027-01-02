import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class DesignSwitchHeader {
    enum Piece: Equatable {
        case bar(words: String, summary: String?, isPlanned: Bool)
        case card(title: String, stay: String, goBack: String)

        init?(_ handoff: HarnessHandoffState) {
            switch handoff.stage {
            case .planned: self = .bar(words: handoff.pickerNote ?? "", summary: nil, isPlanned: true)
            case .prepared: self = .bar(words: handoff.barTitle, summary: handoff.barSummary, isPlanned: false)
            case .uncertain:
                self = .card(title: handoff.deliveryTitle, stay: L10n.format("Stay with %@", handoff.target.displayName),
                             goBack: L10n.format("Go back to %@", handoff.origin.displayName))
            case .none, .sending, .deliveredWithoutReply: return nil
            }
        }

        var isBar: Bool {
            if case .bar = self { true } else { false }
        }
    }

    let view = StackPanel()
    var cancel: @MainActor () -> Void = {}
    var preview: @MainActor () -> Void = {}
    var keep: @MainActor () async -> Void = {}
    var undo: @MainActor () async -> Void = {}
    var field: @MainActor () -> WinUI.Control? = { nil }
    private lazy var bar = DesignSwitchBar(cancel: { [weak self] in self?.press { self?.cancel() } },
                                           preview: { [weak self] in self?.press { self?.preview() } })
    private var card: DesignDeliveryCard?
    private var shown: Piece?
    private var place = NewPlace()

    init() {
        view.padding = DesignParts.sides(8, 8, 8, 0)
        view.visibility = .collapsed
    }

    func show(_ handoff: HarnessHandoffState?) {
        let next = handoff.flatMap(Piece.init)
        guard next != shown else { return }
        let before = shown
        shown = next
        if before.map(\.isBar) != next.map(\.isBar) || Self.isPlanned(before) != Self.isPlanned(next) { place.appear() }
        guard let next else {
            KeptKeyboard.show(view, when: false, or: field())
            view.children.clear()
            card = nil
            return
        }
        KeptKeyboard.keep(in: view, or: field()) {
            switch next {
            case let .bar(words, summary, isPlanned):
                bar.show(words, summary: summary, isPlanned: isPlanned)
                hold(bar.view)
                card = nil
            case let .card(title, stay, goBack):
                let card = DesignDeliveryCard(title: title, stay: stay, goBack: goBack) { [weak self] stays in
                    guard let self, self.place.takesPress, PressOnce.takes() else { return nil }
                    return stays ? self.keep : self.undo
                }
                self.card = card
                hold(card.view)
            }
        }
        view.visibility = .visible
    }

    static func news(_ next: HarnessHandoffState, after before: HarnessHandoffState) -> (line: String?, words: String?) {
        guard next.stage != before.stage || next.target != before.target else { return (nil, nil) }
        return switch next.stage {
        case .planned: ("harness switch: planned \(next.target.rawValue)", next.pickerNote)
        case .prepared: ("harness switch: prepared \(next.target.rawValue)", next.pickerNote)
        case .uncertain: (nil, next.deliveryTitle)
        case .none, .sending, .deliveredWithoutReply: (nil, nil)
        }
    }

    private static func isPlanned(_ piece: Piece?) -> Bool {
        if case .bar(_, _, true)? = piece { true } else { false }
    }

    private func hold(_ part: UIElement) {
        if view.children.size == 1, view.children.getAt(0) == part { return }
        view.children.clear()
        view.children.append(part)
    }

    private func press(_ action: @MainActor () -> Void) {
        if place.takesPress { PressOnce.act(action) }
    }

    static func well(_ child: UIElement, padding: Thickness) -> Border {
        let well = Border()
        well.background = WindowsTheme.well.brush
        well.borderBrush = DesignPartColors.outline.brush
        well.borderThickness = DesignParts.even(1)
        well.backgroundSizing = .outerBorderEdge
        well.cornerRadius = ConversationStyle.corners(12)
        well.padding = padding
        well.child = child
        return well
    }
}

@MainActor
final class DesignSwitchBar {
    let view: Border
    private static let gap: Double = 8
    private let line = Grid()
    private let words = ConversationStyle.prose("", size: DesignParts.wordSize, selectable: false)
    private let summary = DesignParts.words("", size: DesignParts.captionSize, weight: 400)
    private let cancel: Button
    private let preview: Button
    private var hasSummary = false

    init(cancel: @escaping @MainActor () -> Void, preview: @escaping @MainActor () -> Void) {
        let sign = DesignParts.sign("\u{E72A}", size: 12)
        sign.foreground = WindowsTheme.text.brush
        self.cancel = DesignParts.button(L10n.string("Cancel"), as: .quiet, size: .small, action: cancel)
        self.preview = DesignParts.button(L10n.string("View"), as: .quiet, size: .small, action: preview)
        line.columnSpacing = Self.gap
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        words.verticalAlignment = .center
        words.margin = DesignParts.sides(0, 4)
        summary.foreground = WindowsTheme.secondaryText.brush
        ConversationStyle.steadyDigits(summary)
        let parts: [(Int, FrameworkElement)] = [(0, sign), (1, words), (2, summary), (3, self.cancel), (3, self.preview)]
        for (column, part) in parts {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        view = DesignSwitchHeader.well(line, padding: DesignParts.sides(11, 2, 3, 2))
        view.minHeight = 36
        line.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fit(Double(change.newSize.width))
        }
    }

    func show(_ title: String, summary detail: String?, isPlanned: Bool) {
        WholeWords.show(title, in: words)
        summary.text = detail ?? ""
        hasSummary = detail != nil
        HoverHint.show(detail, on: preview)
        let (shown, hidden) = isPlanned ? (cancel, preview) : (preview, cancel)
        shown.visibility = .visible
        KeptKeyboard.handOn(from: hidden, to: shown)
        hidden.visibility = .collapsed
        fit(line.actualWidth)
    }

    private func fit(_ width: Double) {
        guard hasSummary, width > 0 else { return summary.visibility = .collapsed }
        let parts = [words, summary, preview] as [FrameworkElement]
        summary.visibility = .visible
        let wide = Size(width: .infinity, height: .infinity)
        let wanted = parts.reduce(12 + 3 * Self.gap) { total, part in
            try? part.measure(wide)
            return total + Double(part.desiredSize.width)
        }
        summary.visibility = wanted <= width ? .visible : .collapsed
        for part in parts { try? part.invalidateMeasure() }
    }
}

@MainActor
final class DesignDeliveryCard {
    private static let detail =
        "Nothing was sent again. If it arrived, continue here; otherwise go back and your message returns to the message box."
    let view: Border
    private let buttons = WrappingRow(spacing: 8)
    private let action: Action

    typealias Action = @MainActor (_ stays: Bool) -> (@MainActor () async -> Void)?

    init(title: String, stay: String, goBack: String, action: @escaping Action) {
        self.action = action
        let content = StackPanel()
        content.spacing = 8
        let words = ConversationStyle.prose(title, size: DesignParts.wordSize, selectable: false)
        words.fontWeight = UWP.FontWeight(weight: 500)
        try? AutomationProperties.setHeadingLevel(words, .level3)
        let sign = ConversationStyle.icon(ConversationStyle.Glyph.question, size: 13, brush: WindowsTheme.warn.brush)
        content.children.append(ConversationStyle.line(sign, words, spacing: 7))
        content.children.append(ConversationStyle.prose(L10n.string(Self.detail), size: DesignParts.captionSize, tone: .secondary))
        content.children.append(buttons.view)
        view = DesignSwitchHeader.well(content, padding: DesignParts.even(11))
        buttons.fill([DesignParts.button(stay, as: .primary, size: .small) { [weak self] in self?.press(stays: true) },
                      DesignParts.button(goBack, size: .small) { [weak self] in self?.press(stays: false) }])
    }

    private func press(stays: Bool) {
        guard !PressUnderWay.isUnderWay(buttons.view), let work = action(stays) else { return }
        PressUnderWay.show(true, on: buttons.view)
        Task {
            await work()
            PressUnderWay.show(false, on: buttons.view)
        }
    }
}
