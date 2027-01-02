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
        var menu: MailThreadMenu?
        var favorites: Set<MailFavorite.ID>?
        var expanded: Set<String> = []
        var reading: [String: WindowsMailReading]?
    }

    @MainActor
    private struct PlainTools {
        let archive: MailTool
        let read: MailTool
        let star: MailTool
        let original: MailTool

        init(_ look: MailLook) {
            archive = MailTool(MailParts.Glyph.archive, name: L10n.string("Archive"), look: look)
            read = MailTool(MailParts.Glyph.openMail, name: L10n.string("Mark as read"), look: look)
            star = MailTool(MailParts.Glyph.star, name: L10n.string("Star"), look: look)
            original = MailTool(MailParts.Glyph.outside, name: L10n.string("Open in Gmail"), look: look)
        }

        var views: [FrameworkElement] { [archive.view, read.view, star.view, original.view] }
    }

    var takeKey: @MainActor (WindowsKeyChord, Bool) -> Bool = { _, _ in false }
    var print: @MainActor (WindowsMailPrint.Way) -> Void = { _ in } {
        didSet { toolset?.print = print }
    }
    private static let blocksAtOnce = 20

    let view = Grid()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: MailPane.Doors
    private let look: MailLook
    private let scroller = ScrollViewer()
    private lazy var wheel = PageWheel(scroller)
    private let owner = ComposerParts.label("", size: 12, weight: 400)
    private let failure = ConnectorSetupParts.problem()
    private let note = Border()
    private let noteMark = SidebarStyle.glyph(MailParts.Glyph.trash, size: 13)
    private let noteWords: TextBlock
    private let subject: TextBlock
    private let messages = StackPanel()
    private let replies = WrappingRow(spacing: 8)
    private let replyAll: Button
    private let ask: Button
    private let notSpam: Button
    private let restore: Button
    private let plain: PlainTools?
    private let toolset: MailThreadToolset?
    private let questions: MailFolderQuestions
    private let replyBar: MailReplyBar?
    private var blocks: [String: MailMessageBlock] = [:]
    private var order: [String] = []
    private var shown: State?
    private var page: HeldPage?
    private var growing: Task<Void, Never>?

    init(center: MailboxCenter, window: MailWindowState, doors: MailPane.Doors) {
        self.center = center
        self.window = window
        self.doors = doors
        let look = MailLook.current
        self.look = look
        noteWords = ConversationStyle.prose("", size: look.noteSize)
        subject = ConversationStyle.prose("", size: look.subjectSize, semibold: true)
        let questions = MailFolderQuestions(center: center, window: window) { [weak view] in view }
        self.questions = questions
        if look.isDesign {
            let bar = MailReplyBar()
            let noSpam = MailWordButton(L10n.string("Not spam"), sign: MailParts.Glyph.mail)
            let back = MailWordButton(L10n.string("Move out of the Trash"), sign: MailParts.Glyph.restore)
            ask = bar.ask.view
            replyAll = bar.replyAll.view
            notSpam = noSpam.view
            restore = back.view
            toolset = MailThreadToolset(before: [noSpam, back], questions: questions, openLink: doors.openLink,
                                        openInNewTab: doors.openInNewTab)
            plain = nil
            replyBar = bar
        } else {
            ask = Self.accentButton(L10n.string("Ask an agent"), glyph: MailParts.Glyph.ask)
            notSpam = Self.textButton(L10n.string("Not spam"), glyph: MailParts.Glyph.mail)
            restore = Self.textButton(L10n.string("Move out of the Trash"), glyph: MailParts.Glyph.restore)
            replyAll = Self.replyButton(L10n.string("Mail reply all"), glyph: MailParts.Glyph.replyAll)
            toolset = nil
            plain = PlainTools(look)
            replyBar = nil
        }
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

    func takeKeyboard() { KeyboardRest.take(in: scroller) }

    func close() {
        growing?.cancel()
        growing = nil
        for block in blocks.values { block.close() }
    }

    private func layOut() {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        line.children.append(noteMark)
        try? Grid.setColumn(noteWords, 1)
        line.children.append(noteWords)
        note.child = line
        try? AutomationProperties.setHeadingLevel(subject, .level1)
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        KeyboardRest.prepare(scroller)
        if let toolset, let replyBar { layOut(toolset.row, replyBar) } else { layOutPlain() }
    }

    private func layOut(_ tools: MailToolRow, _ replyBar: MailReplyBar) {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        MailParts.dressCard(note, radius: Double(DesignRadiusMetrics.row))
        note.padding = Thickness(left: 13, top: 9, right: 13, bottom: 9)
        let heading = ConnectorSetupParts.column(spacing: 4, [owner, subject])
        let column = ConnectorSetupParts.column(spacing: 16, [note, heading, messages])
        place(column)
        failure.maxWidth = look.column
        failure.margin = Thickness(left: look.side, top: 6, right: look.side, bottom: 6)
        for (row, part) in ([tools.view, failure, scroller, replyBar.view] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            view.children.append(part)
        }
    }

    private func place(_ column: StackPanel) {
        column.maxWidth = look.column + 2 * look.side
        column.padding = Thickness(left: look.side, top: look.above, right: look.side, bottom: 24)
        let ground = Grid()
        ground.children.append(column)
        scroller.content = ground
        page = HeldPage(scroller, holding: ground)
    }

    private func layOutPlain() {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        view.children.append(MailParts.toolbar(owner, [ask, notSpam, restore] + (plain?.views ?? []), right: 16))
        note.padding = Thickness(left: 16, top: 9, right: 16, bottom: 9)
        note.borderBrush = WindowsTheme.separator.brush
        note.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        try? Grid.setRow(note, 1)
        view.children.append(note)
        subject.margin = Thickness(left: 0, top: 0, right: 0, bottom: 14)
        replies.view.margin = Thickness(left: 0, top: 16, right: 0, bottom: 0)
        let column = StackPanel()
        for part in [subject, messages, replies.view] as [UIElement] { column.children.append(part) }
        place(column)
        failure.margin = Thickness(left: 16, top: 6, right: 16, bottom: 6)
        try? Grid.setRow(failure, 2)
        view.children.append(failure)
        try? Grid.setRow(scroller, 3)
        view.children.append(scroller)
    }

    private func listen() {
        let reply = replyBar?.reply.view ?? Self.replyButton(L10n.string("Mail reply"), glyph: MailParts.Glyph.reply)
        let forward = replyBar?.forward.view ?? Self.replyButton(L10n.string("Mail forward"), glyph: MailParts.Glyph.forward)
        replyBar?.trigger.click.addHandler { [weak self] _, _ in self?.write(.reply) }
        for (button, kind) in [(reply, MailComposition.Kind.reply), (replyAll, .replyAll), (forward, .forward)] {
            button.click.addHandler { [weak self] _, _ in self?.write(kind) }
        }
        if replyBar == nil { replies.fill([reply, replyAll, forward]) }
        ask.click.addHandler { [weak self] _, _ in
            guard let self, let thread = self.shown?.thread else { return }
            self.doors.askAgent(thread)
        }
        notSpam.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.notSpam) } }
        restore.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.untrash) } }
        if let plain { listen(to: plain) }
    }

    private func listen(to plain: PlainTools) {
        plain.archive.button.click.addHandler { [weak self] _, _ in PressOnce.act { self?.apply(.archived) } }
        plain.read.button.click.addHandler { [weak self] _, _ in
            guard let self, let summary = self.shown?.thread.summary else { return }
            self.apply(.read(summary.isUnread))
        }
        plain.star.button.click.addHandler { [weak self] _, _ in
            guard let self, let summary = self.shown?.thread.summary else { return }
            self.apply(.starred(!summary.isStarred))
        }
        plain.original.button.click.addHandler { [weak self] _, _ in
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
        if let plain { show(plain, state) }
        if let menu = state.menu { toolset?.show(state.thread, menu: menu) }
        showNote(role)
        ConnectorSetupParts.show(state.failure, in: failure)
        WholeWords.show(MailText.subject(summary.subject), in: subject)
        showMessages(state)
        let last = answered(in: state.thread)
        if let replyBar {
            ConnectorSetupParts.show(replyBar.view, when: last != nil)
            if let last {
                replyBar.show(to: MailText.name(last.from, me: state.account.address), asks: !role.isSetAside,
                              answersAll: last.to.count + last.cc.count > 1)
            }
            return
        }
        ConnectorSetupParts.show(replies.view, when: last != nil)
        ConnectorSetupParts.show(replyAll, when: last.map { $0.to.count + $0.cc.count > 1 } ?? false)
    }

    private func show(_ plain: PlainTools, _ state: State) {
        let summary = state.thread.summary
        plain.archive.show(when: state.role == .inbox)
        plain.star.show(when: state.role != .trash)
        MailParts.change(plain.read.button, glyph: summary.isUnread ? MailParts.Glyph.openMail : MailParts.Glyph.mail,
                         name: L10n.string(summary.isUnread ? "Mark as read" : "Mark as unread"))
        MailParts.change(plain.star.button, glyph: summary.isStarred ? MailParts.Glyph.starred : MailParts.Glyph.star,
                         name: L10n.string(summary.isStarred ? "Remove star" : "Star"))
        MailParts.change(plain.original.button, glyph: MailParts.Glyph.outside,
                         name: L10n.string(state.account.provider == .outlook ? "Open in Outlook" : "Open in Gmail"))
        plain.original.show(when: state.thread.webURL != nil)
    }

    private func showNote(_ role: MailFolderRole) {
        ConnectorSetupParts.show(note, when: role.isSetAside)
        guard role.isSetAside else { return }
        let isSpam = role == .spam
        noteMark.glyph = isSpam ? ConversationStyle.Glyph.warning : MailParts.Glyph.trash
        noteMark.foreground = (isSpam ? SidebarStyle.red : WindowsTheme.secondaryText).brush
        if !look.isDesign { note.background = (isSpam ? ConversationStyle.red.opacity(0.08) : WindowsTheme.subtleFill).brush }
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
                             isOpen: isLast || message.isDraft || state.expanded.contains(message.id),
                             canFold: !isLast && !message.isDraft, readsFiles: state.readsFiles,
                             pictures: state.pictures[message.id] ?? [:],
                             sender: sender(of: message, in: state), reading: state.reading.map { $0[message.id] ?? .init() }))
            block.enableDraft(!state.isBusy)
            next[message.id] = block
            ids.append(message.id)
            block.isParted = ids.count > 1
        }
        let leaving = blocks.filter { next[$0.key] == nil }.map(\.value)
        if leaving.contains(where: { KeptKeyboard(in: $0.view) != nil }) { KeyboardRest.take(in: scroller) }
        for block in leaving { block.close() }
        messages.keepChildren(ids.compactMap { next[$0]?.view }, shown: order.compactMap { blocks[$0]?.view })
        blocks = next
        order = ids
        growSoon(isDone: made.isSuperset(of: all))
    }

    private func sender(of message: MailMessage, in state: State) -> MailMessageBlock.Sender? {
        guard let favorites = state.favorites, message.from.address.caseInsensitiveCompare(state.account.address) != .orderedSame,
              let person = MailFavorite.person(message.from.address, named: message.from.name).checked else { return nil }
        return .init(person: person, isFavorite: favorites.contains(person.id))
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
            toggle: { [window] in window.reading.expanded.formSymmetricDifference([id]) },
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
            toggleFavorite: { [questions] in questions.toggleFavorite($0) },
            bars: .init(
                loadOnce: { [window] in window.reading.picturesOnce.insert(id) },
                loadAlways: { [weak self] in
                    self?.withMessage(id) { $0.center.setLoadsPictures(true, from: $1.from, in: $2.summary.id.accountID) }
                },
                unsubscribe: { [weak self] way in self?.askToUnsubscribe(id, by: way) },
                openPage: { [doors] in doors.openLink($0) }),
            page: .init(openLink: { [doors] in doors.openLink($0) }, scroll: { [weak self] in self?.wheel.turn($0) },
                        takeKey: { [weak self] in self?.takeKey($0, $1) ?? false })))
    }

    private func askToUnsubscribe(_ id: String, by way: MailUnsubscribe.Way) {
        guard let account = shown?.account else { return }
        guard let words = MailReadingWords.unsubscribe(way, from: account.address) else {
            if case let .page(url) = way { doors.openLink(url) }
            return
        }
        withMessage(id) { pane, message, _ in
            AgentParts.confirm(L10n.format("Unsubscribe from %@?", MailReadingWords.name(message.from)), words,
                               action: L10n.string("Unsubscribe"), over: pane.view) { [window = pane.window, center = pane.center] in
                Task { await window.reading.unsubscribe(message, by: way, in: account.id, center) }
            }
        }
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
