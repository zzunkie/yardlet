import Foundation
import UWP
import WinUI

@MainActor
final class MailThreadPane {
    struct State: Equatable {
        var thread: MailThread
        var account: MailAccount
        var role: MailFolderRole
        var failure: String?
        var isBusy = false
        var readsFiles = false
        var pictures: [String: [String: URL]] = [:]
    }

    static let readingWidth: Double = 760
    private static let blocksAtOnce = 20

    let view = Grid()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: MailPane.Doors
    private let scroller = ScrollViewer()
    private lazy var wheel = PageWheel(scroller)
    private let owner = ComposerParts.label("", size: 12, weight: 400)
    private let failure = ConnectorSetupParts.problem()
    private let note = Border()
    private let noteMark = SidebarStyle.glyph(MailParts.Glyph.trash, size: 13)
    private let noteWords = ConversationStyle.prose("", size: 12.5)
    private let subject = ConversationStyle.prose("", size: 20, semibold: true)
    private let messages = StackPanel()
    private let replies = WrappingRow(spacing: 8)
    private let replyAll: Button
    private let ask: Button
    private let notSpam: Button
    private let restore: Button
    private let archive: Button
    private let read: Button
    private let star: Button
    private let original: Button
    private var blocks: [String: MailMessageBlock] = [:]
    private var order: [String] = []
    private var expanded: Set<String> = []
    private var shown: State?
    private var page: HeldPage?
    private var growing: Task<Void, Never>?

    init(center: MailboxCenter, window: MailWindowState, doors: MailPane.Doors) {
        self.center = center
        self.window = window
        self.doors = doors
        ask = Self.accentButton(L10n.string("Ask an agent"), glyph: MailParts.Glyph.ask)
        notSpam = Self.textButton(L10n.string("Not spam"), glyph: MailParts.Glyph.mail)
        restore = Self.textButton(L10n.string("Move out of the Trash"), glyph: MailParts.Glyph.restore)
        archive = MailParts.iconButton(MailParts.Glyph.archive, name: L10n.string("Archive")) {}
        read = MailParts.iconButton(MailParts.Glyph.openMail, name: L10n.string("Mark as read")) {}
        star = MailParts.iconButton(MailParts.Glyph.star, name: L10n.string("Star")) {}
        original = MailParts.iconButton(MailParts.Glyph.outside, name: L10n.string("Open in Gmail")) {}
        replyAll = Self.replyButton(L10n.string("Mail reply all"), glyph: MailParts.Glyph.replyAll)
        layOut()
        listen()
    }

    var key: MailThreadKey? { shown?.thread.summary.id }
    var hasKeyboard: Bool { KeyboardRest.has(scroller) || KeptKeyboard(in: view) != nil }

    func takeKeyboard(at item: MailAttachmentViewer.Item) {
        let index = window.attachments.items.filter { $0.messageID == item.messageID }.firstIndex(of: item)
        guard let button = index.flatMap({ blocks[item.messageID]?.fileButton(at: $0) }) else {
            return KeyboardRest.take(in: scroller)
        }
        try? view.updateLayout()
        WindowKeyboard.give(.programmatic, to: button)
    }

    func close() {
        growing?.cancel()
        growing = nil
        for block in blocks.values { block.close() }
    }

    private func layOut() {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        view.children.append(MailParts.toolbar(owner, [ask, notSpam, restore, archive, read, star, original], right: 16))
        note.padding = Thickness(left: 16, top: 9, right: 16, bottom: 9)
        note.borderBrush = WindowsTheme.separator.brush
        note.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        line.children.append(noteMark)
        try? Grid.setColumn(noteWords, 1)
        line.children.append(noteWords)
        note.child = line
        try? Grid.setRow(note, 1)
        view.children.append(note)
        subject.margin = Thickness(left: 0, top: 0, right: 0, bottom: 14)
        try? AutomationProperties.setHeadingLevel(subject, .level1)
        replies.view.margin = Thickness(left: 0, top: 16, right: 0, bottom: 0)
        let column = StackPanel()
        column.maxWidth = Self.readingWidth + 2 * WindowsTheme.conversationInset
        column.padding = Thickness(left: WindowsTheme.conversationInset, top: 24, right: WindowsTheme.conversationInset, bottom: 24)
        for part in [subject, messages, replies.view] as [UIElement] { column.children.append(part) }
        let ground = Grid()
        ground.children.append(column)
        scroller.content = ground
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        page = HeldPage(scroller, holding: ground)
        KeyboardRest.prepare(scroller)
        failure.margin = Thickness(left: 16, top: 6, right: 16, bottom: 6)
        try? Grid.setRow(failure, 2)
        view.children.append(failure)
        try? Grid.setRow(scroller, 3)
        view.children.append(scroller)
    }

    private func listen() {
        let reply = Self.replyButton(L10n.string("Mail reply"), glyph: MailParts.Glyph.reply)
        let forward = Self.replyButton(L10n.string("Mail forward"), glyph: MailParts.Glyph.forward)
        for (button, kind) in [(reply, MailComposition.Kind.reply), (replyAll, .replyAll), (forward, .forward)] {
            button.click.addHandler { [weak self] _, _ in self?.write(kind) }
        }
        replies.fill([reply, replyAll, forward])
        ask.click.addHandler { [weak self] _, _ in
            guard let self, let thread = self.shown?.thread else { return }
            self.doors.askAgent(thread)
        }
        notSpam.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.notSpam) } }
        restore.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.untrash) } }
        archive.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.archived) } }
        read.click.addHandler { [weak self] _, _ in
            guard let self, let summary = self.shown?.thread.summary else { return }
            self.apply(.read(summary.isUnread))
        }
        star.click.addHandler { [weak self] _, _ in
            guard let self, let summary = self.shown?.thread.summary else { return }
            self.apply(.starred(!summary.isStarred))
        }
        original.click.addHandler { [weak self] _, _ in
            guard let self, let url = self.shown?.thread.webURL else { return }
            self.doors.openLink(url)
        }
    }

    func show(_ state: State) {
        guard state != shown else { return }
        shown = state
        let summary = state.thread.summary, role = state.role
        owner.text = "\(state.account.address) · \(state.account.serviceName)"
        ConnectorSetupParts.show(ask, when: !role.isSetAside)
        ConnectorSetupParts.show(notSpam, when: role == .spam)
        ConnectorSetupParts.show(restore, when: role == .trash)
        ConnectorSetupParts.show(archive, when: role == .inbox)
        ConnectorSetupParts.show(star, when: role != .trash)
        MailParts.change(read, glyph: summary.isUnread ? MailParts.Glyph.openMail : MailParts.Glyph.mail,
                         name: L10n.string(summary.isUnread ? "Mark as read" : "Mark as unread"))
        MailParts.change(star, glyph: summary.isStarred ? MailParts.Glyph.starred : MailParts.Glyph.star,
                         name: L10n.string(summary.isStarred ? "Remove star" : "Star"))
        MailParts.change(original, glyph: MailParts.Glyph.outside,
                         name: L10n.string(state.account.provider == .outlook ? "Open in Outlook" : "Open in Gmail"))
        ConnectorSetupParts.show(original, when: state.thread.webURL != nil)
        showNote(role)
        ConnectorSetupParts.show(state.failure, in: failure)
        WholeWords.show(MailText.subject(summary.subject), in: subject)
        showMessages(state)
        let last = answered(in: state.thread)
        ConnectorSetupParts.show(replies.view, when: last != nil)
        ConnectorSetupParts.show(replyAll, when: last.map { $0.to.count + $0.cc.count > 1 } ?? false)
    }

    private func showNote(_ role: MailFolderRole) {
        ConnectorSetupParts.show(note, when: role.isSetAside)
        guard role.isSetAside else { return }
        let isSpam = role == .spam
        noteMark.glyph = isSpam ? ConversationStyle.Glyph.warning : MailParts.Glyph.trash
        noteMark.foreground = (isSpam ? SidebarStyle.red : WindowsTheme.secondaryText).brush
        note.background = (isSpam ? ConversationStyle.red.opacity(0.08) : WindowsTheme.subtleFill).brush
        WholeWords.show(L10n.string(isSpam
            ? "This message is in Spam. Check who sent it before opening its links or files."
            : "This message is in the Trash."), in: noteWords)
    }

    private func answered(in thread: MailThread) -> MailMessage? {
        thread.messages.last { !$0.isDraft }
    }

    private func showMessages(_ state: State) {
        let lastID = answered(in: state.thread)?.id ?? state.thread.messages.last?.id
        let all = state.thread.messages.map(\.id)
        let made = Set(ListRowSteps.pass(all, made: Set(blocks.keys), atOnce: Self.blocksAtOnce))
        var next: [String: MailMessageBlock] = [:], ids: [String] = []
        for message in state.thread.messages where next[message.id] == nil && made.contains(message.id) {
            let isLast = message.id == lastID
            let block = blocks[message.id] ?? makeBlock(message.id)
            block.show(.init(message: message, me: state.account.address,
                             isOpen: isLast || message.isDraft || expanded.contains(message.id),
                             canFold: !isLast && !message.isDraft, readsFiles: state.readsFiles,
                             pictures: state.pictures[message.id] ?? [:]))
            block.enableDraft(!state.isBusy)
            next[message.id] = block
            ids.append(message.id)
        }
        let leaving = blocks.filter { next[$0.key] == nil }.map(\.value)
        if leaving.contains(where: { KeptKeyboard(in: $0.view) != nil }) { KeyboardRest.take(in: scroller) }
        for block in leaving { block.close() }
        messages.keepChildren(ids.compactMap { next[$0]?.view }, shown: order.compactMap { blocks[$0]?.view })
        blocks = next
        order = ids
        growSoon(isDone: made.isSuperset(of: all))
    }

    private func growSoon(isDone: Bool) {
        growing?.cancel()
        growing = isDone ? nil : Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self, let shown = self.shown else { return }
            self.showMessages(shown)
        }
    }

    private func makeBlock(_ id: String) -> MailMessageBlock {
        MailMessageBlock(doors: .init(
            toggle: { [weak self] in
                guard let self, let shown = self.shown else { return }
                self.expanded.formSymmetricDifference([id])
                self.showMessages(shown)
            },
            sendDraft: { [weak self] in self?.withMessage(id) { $0.window.sendDraft($1, in: $2, center: $0.center) } },
            editDraft: { [weak self] in self?.withMessage(id) { $0.window.edit($1, in: $2, center: $0.center) } },
            discardDraft: { [weak self] in self?.askToDiscard(id) },
            openFile: { [weak self] index in
                guard let viewer = self?.window.attachments else { return }
                let files = viewer.items.filter { $0.messageID == id }
                if files.indices.contains(index) { viewer.show(files[index]) }
            },
            saveFiles: { [weak self] in
                guard let self, let message = self.shown?.thread.messages.first(where: { $0.id == id }) else { return }
                let viewer = self.window.attachments
                MailAttachmentSaving.saveAll(viewer.items(of: message), viewer: viewer, windowHandle: self.doors.windowHandle)
            },
            page: .init(openLink: { [doors] in doors.openLink($0) }, scroll: { [weak self] in self?.wheel.turn($0) })))
    }

    private func askToDiscard(_ id: String) {
        guard window.draftInHand == nil else { return }
        AgentParts.confirm(L10n.string("Discard this message?"), L10n.string("What you wrote is deleted, also from Drafts."),
                           action: L10n.string("Discard message"), over: view) { [weak self] in
            self?.withMessage(id) { $0.window.discardDraft($1, in: $2, center: $0.center) }
        }
    }

    private func withMessage(_ id: String, _ action: (MailThreadPane, MailMessage, MailThread) -> Void) {
        guard let thread = shown?.thread, let message = thread.messages.first(where: { $0.id == id }) else { return }
        action(self, message, thread)
    }

    private func apply(_ change: MailThreadChange) {
        window.apply(change, in: center)
    }

    private func write(_ kind: MailComposition.Kind) {
        guard let shown, let last = answered(in: shown.thread) else { return }
        window.write(kind, account: shown.account, message: last, in: shown.thread, center: center)
    }

    private static func textButton(_ title: String, glyph: String) -> Button {
        let button = ComposerParts.control(title: title, glyph: glyph, tint: WindowsTheme.text) { $0.title.maxWidth = 240 }
        button.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
        return button
    }

    private static func accentButton(_ title: String, glyph: String) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: WindowsTheme.accentSoftFill.brush, pointerOver: WindowsTheme.dropFill.brush,
                                pressed: WindowsTheme.dropFill.brush, border: WindowsTheme.accentSoftBorder.brush)
        MailParts.dress(button, title: title, glyph: glyph, size: 13, mark: 11.5, color: WindowsTheme.accentText, height: 26,
                        inset: 9)
        button.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
        return button
    }

    private static func replyButton(_ title: String, glyph: String) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: WindowsTheme.elevated.brush, border: WindowsTheme.strongSeparator.brush)
        MailParts.dress(button, title: title, glyph: glyph, color: WindowsTheme.text, height: 29, inset: 12)
        return button
    }
}
