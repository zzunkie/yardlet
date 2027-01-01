import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskFailure {
    let view = Grid()
    private let words = TextBlock()
    private let links: StackPanel
    private var report: PrivateFeedbackContext?
    private var reportPublicly: @MainActor () -> Void = {}
    private var widths = (words: 0.0, links: 0.0)
    private static var mark: Double { TextScale.shared.value.room(14, holding: 12) }

    init() {
        let report = Self.link("Send problem report"), publicReport = Self.link("Report a Problem…")
        links = ConversationStyle.row([report, publicReport], spacing: 10)
        links.verticalAlignment = .top
        view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 10)
        view.visibility = .collapsed
        view.rowSpacing = 4
        SidebarStyle.columns(view, [SidebarStyle.pixels(Self.mark + 6), GridLength(value: 1000, gridUnitType: .star),
                                    SidebarStyle.auto, SidebarStyle.star])
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto])
        let mark = ComposerParts.glyph(ComposerParts.Glyph.warning, size: 12, color: SidebarStyle.red)
        mark.horizontalAlignment = .left
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        view.children.append(mark)
        words.fontSize = 12
        words.foreground = WindowsTheme.text.brush
        words.textWrapping = .wrap
        words.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: words)
        WholeWords.offerCopy(on: words, changes: true)
        try? Grid.setColumn(words, 1)
        view.children.append(words)
        view.children.append(links)
        HoverHint.show(L10n.string("Tell the Yardlet team privately what happened"), on: report)
        report.click.addHandler { [weak self] _, _ in
            if let self, let context = self.report { FeedbackDialog.open(context, from: self.view) }
        }
        publicReport.click.addHandler { [weak self] _, _ in self?.reportPublicly() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(_ message: String, report: PrivateFeedbackContext, reportPublicly: @escaping @MainActor () -> Void) {
        self.report = report
        self.reportPublicly = reportPublicly
        view.visibility = .visible
        guard message != WholeWords.plain(words.text) else { return }
        WholeWords.show(message, in: words)
        widths = (HomeRows.width(words) + 1, HomeRows.width(links))
        fit()
    }

    func hide() {
        report = nil
        view.visibility = .collapsed
    }

    private func fit() {
        let room = view.actualWidth - Self.mark - 6
        let isBeside = room <= 0 || widths.words + 10 + widths.links <= room
        view.columnDefinitions.getAt(1)?.maxWidth = isBeside ? widths.words : .infinity
        links.margin = Thickness(left: isBeside ? 10 : 0, top: 0, right: 0, bottom: 0)
        try? Grid.setRow(links, isBeside ? 0 : 1)
        try? Grid.setColumn(links, isBeside ? 2 : 1)
        try? Grid.setColumnSpan(links, isBeside ? 1 : 3)
    }

    private static func link(_ title: String) -> HyperlinkButton {
        let button = HyperlinkButton()
        button.content = L10n.string(title)
        button.fontSize = 12
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        return button
    }
}
