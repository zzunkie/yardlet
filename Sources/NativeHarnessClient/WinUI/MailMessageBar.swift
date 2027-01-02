import Foundation
import UWP
import WinUI

@MainActor
final class MailMessageBar {
    private static let gap: Double = 12
    private static let spacing: Double = 6
    private static let size = DesignParts.wordSize

    let view = Border()
    private let line = Grid()
    private let label = Grid()
    private let actions: [FrameworkElement]
    private let row: WrappingRow
    private var isBeside: Bool?

    init(_ glyph: String, _ words: String, isBad: Bool = false, _ actions: [FrameworkElement] = []) {
        self.actions = actions
        row = WrappingRow(spacing: Self.spacing, actions)
        let sign = ConversationStyle.icon(glyph, size: 13, brush: WindowsTheme.secondaryText.brush)
        sign.verticalAlignment = .top
        sign.margin = DesignParts.sides(0, 2, 0, 0)
        let text = ConversationStyle.prose(words, size: Self.size, selectable: false)
        if isBad { text.foreground = WindowsTheme.bad.brush }
        label.columnSpacing = 9
        label.verticalAlignment = .center
        SidebarStyle.columns(label, [SidebarStyle.auto, SidebarStyle.star])
        try? Grid.setColumn(text, 1)
        label.children.append(sign)
        label.children.append(text)
        line.columnSpacing = Self.gap
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        MailParts.rows(line, [SidebarStyle.auto, SidebarStyle.auto])
        line.children.append(label)
        line.verticalAlignment = .center
        if !actions.isEmpty { line.children.append(row.view) }
        row.view.verticalAlignment = .center
        MailParts.dressCard(view, radius: Double(DesignMailMetrics.messageBarRadius))
        view.padding = DesignParts.sides(14, 7, 8, 7)
        view.minHeight = TextScale.shared.value.height(Double(DesignMailMetrics.messageBar), holding: Self.size)
        view.child = line
        place(isBeside: true)
        line.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fit(Double(change.newSize.width))
        }
    }

    private func fit(_ width: Double) {
        guard width > 0, !actions.isEmpty else { return }
        let wanted = MailParts.widths(of: [label] + actions)
        for part in [label] + actions { try? part.invalidateMeasure() }
        place(isBeside: MailLook.barFits(label: wanted[0], actions: Array(wanted.dropFirst()), gap: Self.gap,
                                         spacing: Self.spacing, in: width))
    }

    private func place(isBeside: Bool) {
        guard isBeside != self.isBeside else { return }
        self.isBeside = isBeside
        try? Grid.setColumnSpan(label, isBeside && !actions.isEmpty ? 1 : 2)
        try? Grid.setRow(row.view, isBeside ? 0 : 1)
        try? Grid.setColumn(row.view, isBeside ? 1 : 0)
        try? Grid.setColumnSpan(row.view, isBeside ? 1 : 2)
        row.view.margin = DesignParts.sides(0, isBeside ? 0 : 8, 0, 0)
    }
}

@MainActor
final class MailReadingBars {
    struct Doors {
        var loadOnce: @MainActor () -> Void = {}
        var loadAlways: @MainActor () -> Void = {}
        var unsubscribe: @MainActor (MailUnsubscribe.Way) -> Void = { _ in }
        var openPage: @MainActor (URL) -> Void = { _ in }
    }

    private static let gap: Double = 14
    private static let megaphone = "\u{E789}"

    let view = StackPanel()
    private let doors: Doors
    private var shown: [WindowsMailBar] = []
    private var bars: [MailMessageBar] = []
    private var place = NewPlace()

    init(doors: Doors) {
        self.doors = doors
        view.spacing = Self.gap
        view.visibility = .collapsed
    }

    func show(_ next: [WindowsMailBar], rest: @MainActor () -> Void) {
        guard next != shown else { return }
        let kept = KeptKeyboard(in: view), before = shown
        if !before.isEmpty { place.appear() }
        bars = next.map { bar in before.firstIndex(of: bar).map { bars[$0] } ?? make(bar) }
        shown = next
        view.children.clear()
        for bar in bars { view.children.append(bar.view) }
        view.visibility = next.isEmpty ? .collapsed : .visible
        if let kept, !kept.stays(in: view), !kept.returns(to: view) { rest() }
        guard view.isLoaded, let news = WindowsMailBar.news(next, after: before) else { return }
        ScreenReader.say(news, from: view)
    }

    private func make(_ bar: WindowsMailBar) -> MailMessageBar {
        switch bar {
        case let .pictures(sender, keepsSender):
            var actions = [button(L10n.string("Load Images Once")) { $0.loadOnce() }]
            if keepsSender {
                let always = button(L10n.format("Always Load from %@", MailReadingWords.name(sender))) { $0.loadAlways() }
                HoverHint.show(sender.address, on: always)
                actions.append(always)
            }
            return MailMessageBar(ConversationStyle.Glyph.picture, bar.words, actions)
        case .blocked: return MailMessageBar(ConversationStyle.Glyph.picture, bar.words)
        case let .offer(way): return MailMessageBar(Self.megaphone, bar.words, [unsubscribe(way)])
        case .sending:
            let ring = ConversationStyle.spinner(size: 14)
            try? AutomationProperties.setName(ring, bar.words)
            return MailMessageBar(Self.megaphone, bar.words, [ring])
        case .done: return MailMessageBar(ConversationStyle.Glyph.check, bar.words)
        case let .failed(_, way):
            var actions = [unsubscribe(way)]
            if case let .oneClick(url) = way { actions.append(button(L10n.string("Open Page")) { $0.openPage(url) }) }
            return MailMessageBar(Self.megaphone, bar.words, isBad: true, actions)
        }
    }

    private func unsubscribe(_ way: MailUnsubscribe.Way) -> Button {
        button(L10n.string("Unsubscribe")) { $0.unsubscribe(way) }
    }

    private func button(_ title: String, _ action: @escaping @MainActor (Doors) -> Void) -> Button {
        DesignParts.button(title, size: .small) { [weak self] in
            guard let self, self.place.takesPress else { return }
            PressOnce.act { action(self.doors) }
        }
    }
}
