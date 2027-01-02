import Foundation
import UWP
import WinUI

@MainActor
final class MailSelectionPage {
    struct State: Equatable {
        var keys: [MailThreadKey]
        var menu: MailThreadMenu
    }

    private static let gap: Double = 10

    let view = ScrollViewer()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let title = DesignParts.words("", size: 22, weight: 700)
    private let row = WrappingRow(spacing: gap, alignment: .center)
    private let move: MailMoveFlyout
    private var cards: [WindowsMailChoice: MailChoiceCard] = [:]
    private var offered: [WindowsMailChoice] = []
    private var shown: State?

    init(center: MailboxCenter, window: MailWindowState) {
        self.center = center
        self.window = window
        move = MailMoveFlyout(center: center, window: window)
        title.foreground = WindowsTheme.text.brush
        title.textWrapping = .wrap
        title.maxLines = 0
        title.textAlignment = .center
        try? AutomationProperties.setHeadingLevel(title, .level1)
        let cancel = DesignParts.button(L10n.string("Cancel selection"), as: .quiet) { window.picks.clear() }
        cancel.horizontalAlignment = .center
        let column = ConnectorSetupParts.column(spacing: 20, [title, row.view, cancel])
        column.verticalAlignment = .center
        column.margin = DesignParts.even(28)
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        view.content = column
        KeyboardRest.prepare(view)
    }

    func show(_ state: State) {
        guard state != shown else { return }
        shown = state
        title.text = L10n.counted(state.keys.count, "%lld conversation selected", "%lld conversations selected")
        let next = WindowsMailChoice.offered(by: state.menu)
        for choice in next {
            let card = cards[choice] ?? makeCard(choice)
            cards[choice] = card
            card.show(Self.glyph(of: choice, in: state.menu), title: choice.title(in: state.menu))
        }
        guard next != offered else { return }
        for choice in offered where !next.contains(choice) && cards[choice]?.button.focusState != .unfocused {
            KeyboardRest.take(in: view)
        }
        offered = next
        row.fill(next.compactMap { cards[$0]?.button })
    }

    private func makeCard(_ choice: WindowsMailChoice) -> MailChoiceCard {
        MailChoiceCard { [weak self] in
            guard let self, let shown = self.shown else { return }
            guard let change = choice.change(in: shown.menu) else {
                let origins = self.window.origins(of: shown.keys, in: self.center)
                if let button = self.cards[choice]?.button { self.move.show(at: button, moving: origins) }
                return
            }
            self.window.apply(change, to: shown.keys, in: self.center)
        }
    }

    private static func glyph(of choice: WindowsMailChoice, in menu: MailThreadMenu) -> String {
        switch choice {
        case .notSpam: MailParts.Glyph.mail
        case .untrash: MailParts.Glyph.restore
        case .archive: MailParts.Glyph.archive
        case .delete: MailParts.Glyph.trash
        case .move: MailParts.Glyph.folder
        case .read: menu.read ? MailParts.Glyph.openMail : MailParts.Glyph.mail
        case .spam: MailParts.Glyph.spam
        }
    }
}

@MainActor
private final class MailChoiceCard {
    private static let size = DesignMailMetrics.choiceCard
    private static let side: Double = 6
    private static let radius: Double = 16

    let button = Button()
    private let sign = DesignParts.sign("", size: 19)
    private let title = DesignParts.words("", size: Double(DesignTypeMetrics.control), weight: 500)

    init(_ action: @escaping @MainActor () -> Void) {
        let width = TextScale.shared.value.width(Double(Self.size.width), holding: Double(DesignTypeMetrics.control))
        ComposerParts.styleFlat(button, rest: WindowsTheme.cardFill.brush, pointerOver: WindowsTheme.hoverFill.brush,
                                radius: Self.radius)
        DesignParts.ring(around: button)
        sign.foreground = WindowsTheme.text.brush
        sign.minHeight = 24
        title.foreground = WindowsTheme.text.brush
        title.textWrapping = .wrap
        title.maxLines = 2
        title.textAlignment = .center
        title.maxWidth = width - 2 * Self.side
        let column = ConnectorSetupParts.column(spacing: 8, [sign, title])
        for part in [sign, title] as [FrameworkElement] { part.horizontalAlignment = .center }
        button.content = column
        button.width = width
        button.minHeight = Double(Self.size.height)
        button.padding = DesignParts.sides(Self.side, 8)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        button.click.addHandler { _, _ in PressOnce.act { action() } }
    }

    func show(_ glyph: String, title words: String) {
        sign.glyph = glyph
        WholeWords.show(words, in: title)
        try? AutomationProperties.setName(button, words)
    }
}
