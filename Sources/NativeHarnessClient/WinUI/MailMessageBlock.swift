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
        var sender: Sender?
        var reading: WindowsMailReading?
    }

    struct Sender: Equatable {
        var person: MailFavorite
        var isFavorite: Bool
    }

    struct Doors {
        var toggle: @MainActor () -> Void
        var sendDraft: @MainActor () -> Void
        var editDraft: @MainActor () -> Void
        var discardDraft: @MainActor () -> Void
        var openFile: @MainActor (Int) -> Void = { _ in }
        var saveFiles: @MainActor () -> Void = {}
        var toggleFavorite: @MainActor (MailFavorite) -> Void = { _ in }
        var bars = MailReadingBars.Doors()
        var page: MailBodyPage.Doors
    }

    private static let narrowName: Double = 160

    let view = Border()
    var isParted = false {
        didSet {
            guard look.isDesign, isParted != oldValue else { return }
            view.borderThickness = Thickness(left: 0, top: isParted ? 1 : 0, right: 0, bottom: 0)
        }
    }
    private let look = MailLook.current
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
    private lazy var name = MailSenderName(beside: header) { [weak self] in
        guard let self, let person = self.drawn?.sender?.person else { return }
        self.doors.toggleFavorite(person)
    }
    private lazy var bars = MailReadingBars(doors: doors.bars)
    private var drawn: State?

    init(doors: Doors) {
        self.doors = doors
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: look.isDesign ? 0 : 1)
        ComposerParts.styleFlat(header, radius: look.headerRadius)
        header.horizontalAlignment = .stretch
        header.horizontalContentAlignment = .stretch
        header.click.addHandler { [doors] _, _ in doors.toggle() }
        content.spacing = look.partGap
        KeyboardRest.prepare(view)
    }

    func show(_ state: State) {
        var state = state
        state.message.isUnread = false
        guard state != drawn else { return }
        if let drawn, drawn.isOpen, Self.differOnlyInReading(drawn, state) {
            self.drawn = state
            return showReading()
        }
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
        let top: UIElement = look.isDesign ? name.view : header
        content.children.append(top)
        if state.isOpen { fill(state) }
        guard state.message.isDraft else {
            let space = look.space(isOpen: state.isOpen)
            content.margin = Thickness(left: 0, top: space.above, right: 0, bottom: space.below)
            view.child = content
            return
        }
        content.margin = Thickness(left: look.draftLeading, top: 8, right: 14, bottom: 14)
        if look.isDesign { view.child = flatDraftCard() } else { view.child = draftCard() }
    }

    private func keep(_ kept: KeptKeyboard) {
        if header.isTabStop {
            kept.restore(in: content, or: header)
        } else if !kept.returns(to: content) {
            KeyboardRest.take(in: view)
        }
    }

    private static func differOnlyInReading(_ one: State, _ other: State) -> Bool {
        var one = one
        one.reading = other.reading
        return one == other
    }

    private func showReading() {
        guard let drawn, drawn.isOpen, let reading = drawn.reading else { return }
        page?.show(images: reading.loadsPictures)
        let hasPictures = drawn.message.html?.isEmpty == false && page?.mayHaveRemoteContent == true
        bars.show(WindowsMailBar.of(reading, sender: drawn.message.from, hasPictures: hasPictures)) { [weak self] in
            guard let self else { return }
            if header.isTabStop { WindowKeyboard.give(.programmatic, to: header) } else { KeyboardRest.take(in: view) }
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

    private func flatDraftCard() -> Border {
        let bar = Border(), width = Double(DesignMailMetrics.draftBar)
        bar.width = width
        bar.horizontalAlignment = .left
        bar.margin = Thickness(left: 6, top: 10, right: 0, bottom: 10)
        bar.background = ComposerParts.orange.brush
        bar.cornerRadius = ConversationStyle.corners(width / 2)
        let row = Grid()
        row.children.append(bar)
        row.children.append(content)
        draftRow = row
        let card = Border()
        MailParts.dressCard(card, radius: Double(DesignRadiusMetrics.surface))
        card.margin = Thickness(left: 0, top: 14, right: 0, bottom: 14)
        card.child = row
        return card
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
        let inside = look.headerPadding(isOpen: state.isOpen)
        header.padding = Thickness(left: 8, top: inside, right: 8, bottom: inside)
        header.margin = Thickness(left: -8, top: 0, right: -8, bottom: state.isOpen ? -6 : 0)
        header.content = state.isOpen ? openHeader(message, me: state.me, sender: state.sender)
            : foldedHeader(message, me: state.me)
        if look.isDesign { self.name.show(state.isOpen ? state.sender : nil) }
        let name = MailText.name(message.from, me: state.me)
        let rest = state.isOpen ? [Self.time(of: message), MailText.recipients(of: message, me: state.me)].compactMap(\.self)
            : [message.snippet, MailText.listTime(message.date), L10n.string("Collapsed")]
        try? AutomationProperties.setName(header, ([name] + rest).joined(separator: ", "))
    }

    private static func time(of message: MailMessage) -> String? {
        message.date == .distantPast ? nil : MailText.messageTime(message.date)
    }

    private func openHeader(_ message: MailMessage, me: String, sender: Sender?) -> Grid {
        let top = Grid()
        top.columnSpacing = 6
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let address = message.from.name == nil ? nil : ComposerParts.label(message.from.address, size: 12, weight: 400)
        let time = ConversationStyle.steady(ComposerParts.label(Self.time(of: message) ?? "", size: 12, weight: 400))
        let name = ComposerParts.label(MailText.name(message.from, me: me), size: look.nameSize, color: WindowsTheme.text, weight: 600)
        var parts: [FrameworkElement] = [
            look.isDesign && sender != nil ? marking(name, address, in: top) : sharing(name, address, spacing: 6),
            ComposerParts.label(message.isDraft ? L10n.string("Draft") : "", size: 12, color: ComposerParts.orange, weight: 600)
        ]
        if !look.isDesign { parts.append(time) }
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            top.children.append(part)
        }
        let recipients = ComposerParts.label(MailText.recipients(of: message, me: me), size: 12, weight: 400)
        WholeWords.wrap(recipients, lines: 2)
        guard !look.isDesign else {
            let words = ConnectorSetupParts.column(spacing: 1, [top, ending(recipients, time)])
            words.verticalAlignment = .center
            return beside(message.from, words, size: look.face)
        }
        let words = ConnectorSetupParts.column(spacing: 2, [top, recipients])
        return beside(message.from, words, size: look.face)
    }

    private func ending(_ recipients: TextBlock, _ time: TextBlock) -> Grid {
        let line = Grid()
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        if !time.text.isEmpty { time.text = " · " + time.text }
        time.verticalAlignment = .top
        line.children.append(recipients)
        try? Grid.setColumn(time, 1)
        line.children.append(time)
        return line
    }

    private func foldedHeader(_ message: MailMessage, me: String) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        let parts: [FrameworkElement] = [
            sharing(ComposerParts.label(MailText.name(message.from, me: me), size: 13, color: WindowsTheme.text, weight: 600),
                    ComposerParts.label(message.snippet, size: 13, weight: 400), spacing: look.faceGap),
            ConversationStyle.steady(ComposerParts.label(MailText.listTime(message.date), size: 12, weight: 400))
        ]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        line.verticalAlignment = .center
        return beside(message.from, line, size: look.foldedFace)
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

    private func marking(_ name: TextBlock, _ address: TextBlock?, in top: Grid) -> Grid {
        let row = Grid()
        self.name.follow(name)
        row.columnSpacing = 6
        row.horizontalAlignment = .left
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        name.maxWidth = Self.narrowName
        for (column, part) in ([name, address] as [FrameworkElement?]).enumerated() {
            guard let part else { continue }
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        pair = (top, name)
        top.sizeChanged.addHandler { [weak self] _, _ in self?.sharePair() }
        name.sizeChanged.addHandler { [weak self] _, _ in self?.name.place() }
        return row
    }

    private func sharePair() {
        guard let pair, pair.row.actualWidth > 0 else { return }
        let half = (pair.row.actualWidth / 2).rounded(.down)
        if pair.first.maxWidth != half { pair.first.maxWidth = half }
    }

    private func beside(_ sender: MailAddress, _ words: FrameworkElement, size: Double) -> Grid {
        let row = Grid()
        row.columnSpacing = look.faceGap
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        row.children.append(look.isDesign ? MailParts.face(sender, size: size) : MailParts.sender(sender, size: size))
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        return row
    }

    private func saveAll() -> FrameworkElement {
        let title = L10n.string("Save All…"), save: @MainActor () -> Void = { [doors] in doors.saveFiles() }
        guard look.isDesign else { return ConnectorSetupParts.link(title, action: save) }
        let button = DesignParts.button(title, size: .small, action: save)
        button.margin = DesignParts.sides(0, 4, 0, 0)
        button.horizontalAlignment = .left
        return button
    }

    private func fileRows(_ files: [MailAttachment]) -> [[FrameworkElement]] {
        WindowsMailFileRows.of(files, picturesFirst: look.isDesign).map { $0.map { fileButtons[$0] } }
    }

    private func fill(_ state: State) {
        let message = state.message
        draftButtons = []
        fileButtons = []
        var parts: [FrameworkElement] = [body(of: message)]
        if state.reading != nil {
            parts.insert(bars.view, at: 0)
            showReading()
        }
        if !message.attachments.isEmpty, state.readsFiles {
            fileButtons = message.attachments.enumerated().map { index, file in
                MailParts.attachmentButton(file, picture: state.pictures[file.id]) { [doors] in doors.openFile(index) }
            }
            var rows: [FrameworkElement] = fileRows(message.attachments).map { WrappingRow(spacing: 8, $0).view }
            if message.attachments.count > 1 {
                rows.append(saveAll())
            }
            parts.append(ConnectorSetupParts.column(spacing: 6, rows))
        } else if !message.attachments.isEmpty {
            parts.append(ConnectorSetupParts.column(spacing: 4, message.attachments.map {
                MailParts.attachment($0.name, size: $0.size)
            }))
        }
        if message.isDraft {
            draftButtons = look.isDesign ? [
                DesignParts.button(L10n.string("Send"), as: .primary, size: .small) { [doors] in doors.sendDraft() },
                DesignParts.button(L10n.string("Mail edit draft"), size: .small) { [doors] in doors.editDraft() },
                DesignParts.button(L10n.string("Mail discard draft"), as: .quiet, size: .small) { [doors] in
                    doors.discardDraft()
                }
            ] : [
                MailParts.sendButton { [doors] in doors.sendDraft() },
                Self.draftAction("Mail edit draft") { [doors] in doors.editDraft() },
                Self.draftAction("Mail discard draft") { [doors] in doors.discardDraft() }
            ]
            parts.append(WrappingRow(spacing: 8, draftButtons).view)
        }
        for part in parts {
            part.margin = Thickness(left: look.bodyInset, top: 0, right: 0, bottom: 0)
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
            let words = words ?? MailWords(message.text, size: look.bodySize,
                                           lineHeight: ConversationStyle.lineHeight(look.bodySize) + look.bodyLeading)
            self.words = words
            return words.view
        }
        let page = page ?? MailBodyPage(html: html, text: message.text, loadsImages: drawn?.reading?.loadsPictures ?? false,
                                        doors: doors.page)
        self.page = page
        (page.view.parent as? StackPanel)?.children.clear()
        let body = ConnectorSetupParts.column(spacing: look.pictureGap)
        guard drawn?.reading == nil else {
            page.onPlain = { [weak self] in self?.showReading() }
            body.children.append(page.view)
            return body
        }
        page.onPlain = { [weak self] in self?.pictureStrip?.visibility = .collapsed }
        if !page.showsRemoteContent, page.mayHaveRemoteContent {
            let strip = Grid()
            strip.columnSpacing = 8
            SidebarStyle.columns(strip, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
            let words = ComposerParts.label(
                L10n.string("Images in this message are not loaded, so its sender cannot tell it was read."), size: 12, weight: 400)
            WholeWords.wrap(words)
            let showImages: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                self.page?.show(images: true)
                self.hidePictureStrip()
            }
            let show: ButtonBase = look.isDesign
                ? DesignParts.button(L10n.string("Show images"), size: .mini, action: showImages)
                : ConnectorSetupParts.link(L10n.string("Show images"), action: showImages)
            if !look.isDesign { show.fontSize = 12 }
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
