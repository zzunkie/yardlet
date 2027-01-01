import Foundation
import UWP
import WinUI

@MainActor
final class MailMessageBlock {
    struct State: Equatable {
        var message: MailMessage
        var me: String
        var isOpen: Bool
        var canFold: Bool
        var readsFiles = false
        var pictures: [String: URL] = [:]
    }

    struct Doors {
        var toggle: @MainActor () -> Void
        var sendDraft: @MainActor () -> Void
        var editDraft: @MainActor () -> Void
        var discardDraft: @MainActor () -> Void
        var openFile: @MainActor (Int) -> Void = { _ in }
        var saveFiles: @MainActor () -> Void = {}
        var page: MailBodyPage.Doors
    }

    private static let avatarSize: Double = 30
    private static let inset = avatarSize + 10
    private static let narrowName: Double = 160

    let view = Border()
    private let doors: Doors
    private let header = Button()
    private let content = StackPanel()
    private var page: MailBodyPage?
    private var words: MailWords?
    private var pictureStrip: Grid?
    private var draftRow: Grid?
    private var draftShadow: CardShadow?
    private var draftButtons: [Button] = []
    private var fileButtons: [Button] = []
    private var pair: (row: Grid, first: TextBlock)?
    private var drawn: State?

    init(doors: Doors) {
        self.doors = doors
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        ComposerParts.styleFlat(header, radius: 8)
        header.horizontalAlignment = .stretch
        header.horizontalContentAlignment = .stretch
        header.click.addHandler { [doors] _, _ in doors.toggle() }
        content.spacing = 12
        KeyboardRest.prepare(view)
    }

    func show(_ state: State) {
        var state = state
        state.message.isUnread = false
        guard state != drawn else { return }
        let isNewBody = !state.isOpen || drawn?.isOpen != true || drawn?.message.html != state.message.html
            || drawn?.message.text != state.message.text
        let kept = KeptKeyboard(in: content)
        defer { if let kept, !kept.stays(in: content) { keep(kept) } }
        drawn = state
        showHeader(state)
        content.children.clear()
        if isNewBody { close() }
        draftRow?.children.clear()
        draftRow = nil
        view.child = nil
        content.children.append(header)
        if state.isOpen { fill(state) }
        guard state.message.isDraft else {
            content.margin = Thickness(left: 0, top: state.isOpen ? 10 : 6, right: 0, bottom: state.isOpen ? 16 : 6)
            view.child = content
            return
        }
        content.margin = Thickness(left: 16, top: 8, right: 14, bottom: 14)
        view.child = draftCard()
    }

    private func keep(_ kept: KeptKeyboard) {
        if header.isTabStop {
            kept.restore(in: content, or: header)
        } else if !kept.returns(to: content) {
            KeyboardRest.take(in: view)
        }
    }

    private func hidePictureStrip() {
        guard let pictureStrip else { return }
        if !header.isTabStop, KeptKeyboard(in: pictureStrip) != nil { KeyboardRest.take(in: view) }
        KeptKeyboard.show(pictureStrip, when: false, or: header)
    }

    func close() {
        page?.close()
        page = nil
        words?.close()
        words = nil
    }

    func fileButton(at index: Int) -> Button? {
        drawn?.isOpen == true && fileButtons.indices.contains(index) ? fileButtons[index] : nil
    }

    func enableDraft(_ isEnabled: Bool) {
        for button in draftButtons { PressUnderWay.show(!isEnabled, on: button) }
    }

    private func draftCard() -> Grid {
        let radius = WindowsTheme.panelCornerRadius, bar = Border()
        bar.width = radius + 4
        bar.horizontalAlignment = .left
        bar.background = ConversationStyle.orange.solid.brush
        bar.cornerRadius = CornerRadius(topLeft: radius - 1, topRight: 0, bottomRight: 0, bottomLeft: radius - 1)
        let paper = Border()
        paper.margin = Thickness(left: 3, top: 0, right: 0, bottom: 0)
        paper.background = WindowsTheme.elevated.brush
        paper.cornerRadius = CornerRadius(topLeft: radius - 4, topRight: radius - 1, bottomRight: radius - 1,
                                          bottomLeft: radius - 4)
        let row = Grid()
        for part in [bar, paper, content] as [UIElement] { row.children.append(part) }
        draftRow = row
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(radius)
        card.child = row
        let shadow = CardShadow(cornerRadius: radius, fill: WindowsTheme.elevated)
        draftShadow = shadow
        let raised = Grid()
        raised.margin = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        raised.children.append(shadow.view)
        raised.children.append(card)
        return raised
    }

    private func showHeader(_ state: State) {
        let message = state.message, canPress = !state.isOpen || state.canFold
        header.isHitTestVisible = canPress
        header.isTabStop = canPress
        header.padding = Thickness(left: 8, top: 6, right: 8, bottom: 6)
        header.margin = Thickness(left: -8, top: 0, right: -8, bottom: state.isOpen ? -6 : 0)
        header.content = state.isOpen ? openHeader(message, me: state.me) : foldedHeader(message, me: state.me)
        let name = MailText.name(message.from, me: state.me)
        let rest = state.isOpen ? [MailText.messageTime(message.date), MailText.recipients(of: message, me: state.me)]
            : [message.snippet, MailText.listTime(message.date), L10n.string("Collapsed")]
        try? AutomationProperties.setName(header, ([name] + rest).joined(separator: ", "))
    }

    private func openHeader(_ message: MailMessage, me: String) -> Grid {
        let top = Grid()
        top.columnSpacing = 6
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let address = message.from.name == nil ? nil : ComposerParts.label(message.from.address, size: 12, weight: 400)
        let parts: [FrameworkElement] = [
            sharing(ComposerParts.label(MailText.name(message.from, me: me), size: 13.5, color: WindowsTheme.text, weight: 600),
                    address, spacing: 6),
            ComposerParts.label(message.isDraft ? L10n.string("Draft") : "", size: 12, color: ComposerParts.orange, weight: 600),
            ConversationStyle.steady(ComposerParts.label(MailText.messageTime(message.date), size: 12, weight: 400))
        ]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            top.children.append(part)
        }
        let recipients = ComposerParts.label(MailText.recipients(of: message, me: me), size: 12, weight: 400)
        WholeWords.wrap(recipients, lines: 2)
        let words = ConnectorSetupParts.column(spacing: 2, [top, recipients])
        return beside(message.from, words)
    }

    private func foldedHeader(_ message: MailMessage, me: String) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        let parts: [FrameworkElement] = [
            sharing(ComposerParts.label(MailText.name(message.from, me: me), size: 13, color: WindowsTheme.text, weight: 600),
                    ComposerParts.label(message.snippet, size: 13, weight: 400), spacing: 10),
            ConversationStyle.steady(ComposerParts.label(MailText.listTime(message.date), size: 12, weight: 400))
        ]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        line.verticalAlignment = .center
        return beside(message.from, line)
    }

    private func sharing(_ first: TextBlock, _ second: TextBlock?, spacing: Double) -> Grid {
        let row = Grid()
        guard let second else {
            pair = nil
            row.children.append(first)
            return row
        }
        row.columnSpacing = spacing
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        first.maxWidth = Self.narrowName
        try? Grid.setColumn(second, 1)
        row.children.append(first)
        row.children.append(second)
        pair = (row, first)
        row.sizeChanged.addHandler { [weak self] _, _ in self?.sharePair() }
        return row
    }

    private func sharePair() {
        guard let pair, pair.row.actualWidth > 0 else { return }
        let half = (pair.row.actualWidth / 2).rounded(.down)
        if pair.first.maxWidth != half { pair.first.maxWidth = half }
    }

    private func beside(_ sender: MailAddress, _ words: FrameworkElement) -> Grid {
        let row = Grid()
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        row.children.append(MailParts.sender(sender, size: Self.avatarSize))
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        return row
    }

    private func fill(_ state: State) {
        let message = state.message
        draftButtons = []
        fileButtons = []
        var parts: [FrameworkElement] = [body(of: message)]
        if !message.attachments.isEmpty, state.readsFiles {
            fileButtons = message.attachments.enumerated().map { index, file in
                MailParts.attachmentButton(file, picture: state.pictures[file.id]) { [doors] in doors.openFile(index) }
            }
            let files = WrappingRow(spacing: 8, fileButtons)
            var rows: [FrameworkElement] = [files.view]
            if message.attachments.count > 1 {
                rows.append(ConnectorSetupParts.link(L10n.string("Save All…")) { [doors] in doors.saveFiles() })
            }
            parts.append(ConnectorSetupParts.column(spacing: 6, rows))
        } else if !message.attachments.isEmpty {
            parts.append(ConnectorSetupParts.column(spacing: 4, message.attachments.map {
                MailParts.attachment($0.name, size: $0.size)
            }))
        }
        if message.isDraft {
            draftButtons = [
                MailParts.sendButton { [doors] in doors.sendDraft() },
                Self.draftAction("Mail edit draft") { [doors] in doors.editDraft() },
                Self.draftAction("Mail discard draft") { [doors] in doors.discardDraft() }
            ]
            parts.append(WrappingRow(spacing: 8, draftButtons).view)
        }
        for part in parts {
            part.margin = Thickness(left: Self.inset, top: 0, right: 0, bottom: 0)
            content.children.append(part)
        }
    }

    private static func draftAction(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.control(title: L10n.string(title), tint: WindowsTheme.text)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private func body(of message: MailMessage) -> FrameworkElement {
        guard let html = message.html, !html.isEmpty else {
            let words = words ?? MailWords(message.text, lineHeight: ConversationStyle.lineHeight(13.5) + 4)
            self.words = words
            return words.view
        }
        let page = page ?? MailBodyPage(html: html, text: message.text, doors: doors.page)
        self.page = page
        (page.view.parent as? StackPanel)?.children.clear()
        let body = ConnectorSetupParts.column(spacing: 8)
        page.onPlain = { [weak self] in self?.pictureStrip?.visibility = .collapsed }
        if !page.showsRemoteContent, page.mayHaveRemoteContent {
            let strip = Grid()
            strip.columnSpacing = 8
            SidebarStyle.columns(strip, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
            let words = ComposerParts.label(
                L10n.string("Images in this message are not loaded, so its sender cannot tell it was read."), size: 12, weight: 400)
            WholeWords.wrap(words)
            let show = ConnectorSetupParts.link(L10n.string("Show images")) { [weak self] in
                guard let self else { return }
                self.page?.showImages()
                self.hidePictureStrip()
            }
            show.fontSize = 12
            let parts: [FrameworkElement] = [ConversationStyle.icon(ConversationStyle.Glyph.picture), words, show]
            for (column, part) in parts.enumerated() {
                try? Grid.setColumn(part, Int32(column))
                strip.children.append(part)
            }
            body.children.append(strip)
            pictureStrip = strip
        }
        body.children.append(page.view)
        return body
    }
}
