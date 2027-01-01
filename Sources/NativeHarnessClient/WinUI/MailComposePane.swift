import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
private final class MailField {
    let box = TextBox()
    var onChange: @MainActor (String) -> Void = { _ in }
    private var value = ""
    private var written = ""
    private var takesLists = false

    init(_ label: String) {
        ComposerParts.styleBare(box)
        box.fontSize = 13
        box.verticalAlignment = .center
        box.minHeight = 0
        try? AutomationProperties.setName(box, label)
        box.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        DroppedWords.take(on: box) { [weak self] words in
            let list = self?.takesLists == true ? MailAddressList.joined(words) : ""
            return list.isEmpty ? words : list
        }
    }

    func show(_ value: String) {
        guard value != self.value else { return }
        self.value = value
        box.text = value
        written = FeedbackDialog.lines(box.text)
    }

    func typed() {
        let text = FeedbackDialog.lines(box.text)
        guard text != written else { return }
        written = text
        value = text
        onChange(text)
    }

    func takeLists(window: @escaping @MainActor () -> UInt64) {
        takesLists = true
        box.paste.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled, let text = WindowsClipboard.text(window: window()) else { return }
            let list = MailAddressList.joined(text)
            guard list != text, !list.isEmpty else { return }
            args.handled = true
            self.box.selectedText = list
            try? self.box.select(self.box.selectionStart + self.box.selectionLength, 0)
        }
    }
}

@MainActor
final class MailComposePane {
    private struct Drawing: Equatable {
        var composition: MailComposition
        var address: String
        var choices: [MailAccount]
        var isWaiting: Bool
        var isSending: Bool
        var isSaving: Bool
        var failure: String?

        var isGoing: Bool { isWaiting || isSending }
    }

    private static let saveDelay: Duration = .seconds(10)
    private static let fields: [(name: String, path: WritableKeyPath<MailComposition, String>)] = [
        ("Mail field to", \.to), ("Mail field cc", \.cc), ("Mail field bcc", \.bcc), ("Mail field subject", \.subject)
    ]

    let view = Grid()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let windowHandle: @MainActor () -> UInt64
    private let look: MailLook
    private let title = ComposerParts.label("", size: 13, color: WindowsTheme.text, weight: 600)
    private let from = Border()
    private let status = ComposerParts.label("", size: 12, weight: 400)
    private let attach: MailTool
    private let discard: MailTool
    private let close: MailTool
    private let send: Button
    private let tools: MailToolRow?
    private let strip = Border()
    private let sending = ConversationStyle.spinner()
    private let undo: ButtonBase
    private let failure = ConnectorSetupParts.problem()
    private let form = Grid()
    private let entries = fields.map { MailField(L10n.string($0.name)) }
    private let body = MailField(L10n.string("Message"))
    private let bccRow: Grid
    private let addBcc: Button
    private let attachments = StackPanel()
    private var removers: [Button] = []
    private var sender: Button?
    private var held: HeldFocus?
    private var showsBcc = false
    private var drawn: Drawing?
    private var timed: [String]?
    private var saving: Task<Void, Never>?
    private var generation = 0
    private var isStopped = false
    var takesUndo = false
    private let typing = DraftTyping()

    init(center: MailboxCenter, window: MailWindowState, windowHandle: @escaping @MainActor () -> UInt64) {
        self.center = center
        self.window = window
        self.windowHandle = windowHandle
        let look = MailLook.current
        self.look = look
        attach = MailTool(MailParts.Glyph.attachment, name: L10n.string("Attach files…"), look: look)
        discard = MailTool(MailParts.Glyph.trash, name: L10n.string("Discard message"), look: look)
        close = MailTool("\u{E711}", name: L10n.string("Close and keep as draft"), size: 11, look: look)
        if look.isDesign {
            let words = MailWordButton(L10n.string("Send"), as: .primary, sign: MailParts.Glyph.sendFilled, keepsSign: true)
            send = words.view
            tools = MailToolRow(tools: [attach, discard, close], after: [words], status: status)
            undo = DesignParts.button(L10n.string("Undo send"), size: .small) {}
            addBcc = DesignParts.button(L10n.string("Bcc"), as: .quiet, size: .mini) {}
        } else {
            send = MailParts.sendButton(glyph: MailParts.Glyph.sendFilled) {}
            tools = nil
            let link = ConnectorSetupParts.link(L10n.string("Undo send")) {}
            link.fontSize = 12.5
            link.fontWeight = UWP.FontWeight(weight: 500)
            undo = link
            addBcc = ConversationStyle.plainButton(ComposerParts.label(L10n.string("Bcc"), size: 12), name: L10n.string("Bcc")) {}
        }
        bccRow = Grid()
        layOut()
        listen()
        follow()
        typing.keep = { [weak self] in self?.takeTyped() }
        TextScale.shared.follow(self) { [weak self] in self?.fitNames() }
    }

    private func fitNames() {
        for index in entries.indices {
            let row = index == 2 ? bccRow : form.children.getAt(UInt32(index)) as? Grid
            row?.columnDefinitions.getAt(0)?.width = SidebarStyle.words(look.fieldName, size: look.fieldSize)
        }
    }

    func stop() {
        isStopped = true
        typing.keep = {}
        generation += 1
        saving?.cancel()
    }

    private func layOut() {
        KeyboardRest.prepare(strip)
        strip.visibility = .collapsed
        layOutForm()
        if let tools { layOut(tools) } else { layOutPlain() }
    }

    private func layOut(_ tools: MailToolRow) {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        title.fontSize = Double(DesignTypeMetrics.section)
        try? AutomationProperties.setHeadingLevel(title, .level1)
        let sender = ConnectorSetupParts.line(spacing: 6, [ComposerParts.label(L10n.string("From"), size: 12, weight: 400), from])
        let heading = ConnectorSetupParts.column(spacing: 4, [title, sender])
        heading.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        MailParts.dressCard(strip, radius: Double(DesignRadiusMetrics.surface))
        strip.padding = Thickness(left: 13, top: 7, right: 7, bottom: 7)
        strip.minHeight = 44
        strip.margin = Thickness(left: 0, top: 0, right: 0, bottom: 10)
        strip.child = sendingLine(size: 13)
        failure.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
        let head = ConnectorSetupParts.column(spacing: 0, [heading, strip, failure, SidePanelParts.rule()])
        head.maxWidth = look.column + 2 * look.side
        head.padding = Thickness(left: look.side, top: look.above, right: look.side, bottom: 0)
        for (row, part) in ([tools.view, head, form] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            view.children.append(part)
        }
    }

    private func sendingLine(size: Double) -> Grid {
        let line = ConnectorSetupParts.ending(ConnectorSetupParts.line(spacing: 8, [
            sending,
            ComposerParts.label(L10n.string("Sending…"), size: size, color: WindowsTheme.text, weight: 400)
        ]), [undo])
        line.verticalAlignment = look.isDesign ? .center : .stretch
        return line
    }

    private func layOutPlain() {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        for button in [attach.button, discard.button, close.button, send] {
            button.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        }
        from.verticalAlignment = .center
        let dot = ComposerParts.label("·", color: WindowsTheme.tertiaryText)
        view.children.append(MailParts.toolbar(ConnectorSetupParts.line(spacing: 6, [title, dot, from]),
                                               [status, attach.view, discard.view, close.view, send], right: 16))
        strip.padding = Thickness(left: 16, top: 8, right: 16, bottom: 8)
        strip.background = WindowsTheme.subtleFill.brush
        strip.borderBrush = WindowsTheme.separator.brush
        strip.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        strip.child = sendingLine(size: 12.5)
        try? Grid.setRow(strip, 1)
        view.children.append(strip)
        failure.margin = Thickness(left: 16, top: 6, right: 16, bottom: 6)
        try? Grid.setRow(failure, 2)
        view.children.append(failure)
        try? Grid.setRow(form, 3)
        view.children.append(form)
    }

    private func layOutForm() {
        form.maxWidth = look.column + 2 * look.side
        form.padding = Thickness(left: look.side, top: look.formAbove, right: look.side, bottom: look.formBelow)
        MailParts.rows(form, Array(repeating: SidebarStyle.auto, count: 5) + [SidebarStyle.star])
        for (index, entry) in entries.enumerated() {
            let row = index == 2 ? bccRow : Grid()
            row.columnSpacing = look.fieldGap
            row.minHeight = look.fieldRow
            SidebarStyle.columns(row, [SidebarStyle.words(look.fieldName, size: look.fieldSize), SidebarStyle.star,
                                       SidebarStyle.auto])
            let label = ComposerParts.label(L10n.string(Self.fields[index].name), size: look.fieldSize, weight: 400)
            try? AutomationProperties.setAccessibilityView(label, .raw)
            row.children.append(label)
            try? Grid.setColumn(entry.box, 1)
            row.children.append(entry.box)
            if index == 1 {
                addBcc.verticalAlignment = .center
                try? Grid.setColumn(addBcc, 2)
                row.children.append(addBcc)
            }
            row.children.append(Self.underline(row))
            try? Grid.setRow(row, Int32(index))
            form.children.append(row)
        }
        attachments.spacing = look.isDesign ? 8 : 4
        attachments.padding = Thickness(left: 0, top: look.isDesign ? 10 : 8, right: 0, bottom: 0)
        attachments.visibility = .collapsed
        try? Grid.setRow(attachments, 4)
        form.children.append(attachments)
        body.box.acceptsReturn = true
        HeldKeys.repeats(in: body.box)
        body.box.textWrapping = .wrap
        body.box.fontSize = look.bodySize
        body.box.verticalAlignment = .stretch
        body.box.verticalContentAlignment = .top
        body.box.isSpellCheckEnabled = true
        body.box.margin = Thickness(left: 0, top: look.writingAbove, right: 0, bottom: 0)
        try? ScrollViewer.setVerticalScrollBarVisibility(body.box, .auto)
        try? Grid.setRow(body.box, 5)
        form.children.append(body.box)
    }

    private static func underline(_ row: Grid) -> Border {
        let line = SidePanelParts.rule()
        line.verticalAlignment = .bottom
        try? Grid.setColumnSpan(line, 3)
        return line
    }

    private func listen() {
        for (field, entry) in zip(Self.fields, entries) {
            entry.onChange = { [weak self] in self?.window.composition?[keyPath: field.path] = $0 }
        }
        body.onChange = { [weak self] in self?.window.composition?.body = $0 }
        for entry in entries.dropLast() { entry.takeLists(window: windowHandle) }
        attach.button.click.addHandler { [weak self] _, _ in self?.chooseFiles() }
        discard.button.click.addHandler { [weak self] _, _ in
            self?.askToDiscard()
        }
        close.button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.takeTyped()
            self.window.close(in: self.center)
        }
        send.click.addHandler { [weak self] _, _ in self?.sendNow() }
        undo.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.window.undoSend()
            self.follow()
            self.held?.restore()
        }
        addBcc.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.showsBcc = true
            self.showBcc()
            try? self.view.updateLayout()
            _ = try? self.entries[2].box.focus(.programmatic)
        }
        view.loaded.addHandler { [weak self] _, _ in self?.focusFirst() }
    }

    private func focusFirst() {
        guard !WindowKeyboard.waits(for: view, isNew: true, { [weak self] in self?.focusFirst() }) else { return }
        guard drawn?.isGoing != true else {
            if takesUndo { takeKeyboard() }
            return
        }
        guard !SidebarRowSteps.holdsKeyboard(in: view) else { return }
        guard let kind = window.composition?.kind else { return }
        let isAnswer = kind == .reply || kind == .replyAll
        let box = isAnswer ? body.box : entries[0].box
        if isAnswer { try? box.select(0, 0) }
        _ = try? box.focus(.programmatic)
    }

    var hasKeyboard: Bool { KeyboardRest.has(strip) || KeptKeyboard(in: view) != nil }

    func takeKeyboard() {
        guard drawn?.isGoing == true else {
            WindowKeyboard.give(to: body.box)
            return
        }
        if drawn?.isWaiting == true { WindowKeyboard.give(to: undo) } else { KeyboardRest.take(in: strip) }
    }

    func sendNow() {
        guard drawn?.isGoing == false else { return }
        takeTyped()
        window.send(in: center)
    }

    private func askToDiscard() {
        takeTyped()
        guard let id = window.composition?.id else { return }
        guard window.losesByDiscarding else { return window.discard(in: center) }
        AgentParts.confirm(L10n.string("Discard this message?"), L10n.string("What you wrote is deleted, also from Drafts."),
                           action: L10n.string("Discard message"), over: view) { [window, center] in
            if window.composition?.id == id { window.discard(in: center) }
        }
    }

    func takeTyped() {
        for field in entries + [body] { field.typed() }
    }

    private func follow() {
        guard !isStopped else { return }
        generation += 1
        let current = generation
        let drawing = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        if let drawing { draw(drawing) }
    }

    private func read() -> Drawing? {
        guard let composition = window.composition else { return nil }
        let isNew = composition.kind == .new && composition.draftID == nil
        return Drawing(composition: composition, address: center.account(composition.accountID)?.address ?? "",
                       choices: isNew && center.accounts.count > 1 ? center.accounts : [], isWaiting: window.sendsAt != nil,
                       isSending: window.isSending, isSaving: window.isSaving, failure: window.writingFailure)
    }

    private func draw(_ next: Drawing) {
        let old = drawn, composition = next.composition
        guard next != old else { return }
        drawn = next
        title.text = MailText.title(of: composition.kind)
        if old?.address != next.address || old?.choices != next.choices { showFrom(next) }
        status.text = next.isSaving ? L10n.string("Saving…") : composition.draftID != nil ? L10n.string("Saved to Drafts") : ""
        for (field, entry) in zip(Self.fields, entries) { entry.show(composition[keyPath: field.path]) }
        body.show(composition.body)
        tools?.fit()
        showBcc()
        if old == nil || old?.composition.attachments != composition.attachments
            || old?.composition.forwardedMessageID != composition.forwardedMessageID { showAttachments(composition) }
        let isAtUndo = undo.focusState != .unfocused, hadKeyboard = isAtUndo || KeyboardRest.has(strip)
        if isAtUndo, next.isGoing, !next.isWaiting { KeyboardRest.take(in: strip) }
        ConnectorSetupParts.show(strip, when: next.isGoing)
        sending.isActive = next.isGoing
        ConnectorSetupParts.show(undo, when: next.isWaiting)
        ConnectorSetupParts.show(next.failure, in: failure)
        let boxes = entries.map(\.box) + [body.box]
        if next.isGoing, old?.isGoing != true { held = HeldFocus(boxes + [send]) }
        for tool in [attach, discard, close] { tool.enable(!next.isGoing) }
        for button in [send, addBcc] {
            if look.isDesign { button.isEnabled = !next.isGoing } else { ConnectorSetupParts.enable(button, !next.isGoing) }
        }
        for button in removers + [sender].compactMap(\.self) { ConnectorSetupParts.enable(button, !next.isGoing) }
        for box in boxes { box.isEnabled = !next.isGoing }
        if next.isWaiting, old?.isWaiting != true, held != nil {
            try? view.updateLayout()
            WindowKeyboard.give(to: undo)
        }
        if hadKeyboard, !next.isGoing, held?.restore() != true { focusFirst() }
        saveLater(composition.content)
    }

    private func saveLater(_ content: [String]) {
        guard content != timed else { return }
        timed = content
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            await self.window.save(in: self.center)
        }
    }

    private func showBcc() {
        if drawn?.composition.bcc.isEmpty == false { showsBcc = true }
        ConnectorSetupParts.show(bccRow, when: showsBcc)
        ConnectorSetupParts.show(addBcc, when: !showsBcc)
    }

    private func showFrom(_ drawing: Drawing) {
        sender = nil
        guard !drawing.choices.isEmpty else {
            from.child = look.isDesign ? ComposerParts.label(drawing.address, size: 12, color: WindowsTheme.text, weight: 400)
                : ComposerParts.label(drawing.address, size: 12.5, weight: 400)
            return
        }
        let button = ComposerParts.control(title: drawing.address, chevron: true, tint: WindowsTheme.text,
                                           name: L10n.string("From") + ", " + drawing.address) { [look] in
            $0.title.maxWidth = 320
            if look.isDesign { $0.title.fontSize = Double(DesignTypeMetrics.caption) }
        }
        let menu = DesignMenus.menu(of: .mail)
        for account in drawing.choices {
            menu.items.append(ComposerParts.menuItem(account.address) { [weak self] in
                guard let window = self?.window, window.composition?.accountID != account.id else { return }
                window.composition?.draftID = nil
                window.composition?.accountID = account.id
            })
        }
        button.flyout = menu
        sender = button
        from.child = button
    }

    private func showAttachments(_ composition: MailComposition) {
        attachments.children.clear()
        removers = []
        for url in composition.attachments {
            let size = DiskLook.isQuick(url) ? (try? url.fileValues(forKeys: [.fileSizeKey]))?.fileSize : nil
            let line = MailParts.attachment(url.lastPathComponent, size: size)
            let name = L10n.format("Remove %@", url.lastPathComponent)
            let remove = MailParts.iconButton("\u{E711}", name: name, size: 9, side: 20) { [weak self] in
                self?.window.composition?.attachments.removeAll { $0 == url }
            }
            removers.append(remove)
            line.children.append(remove)
            attachments.children.append(line)
        }
        if composition.forwardedMessageID != nil {
            attachments.children.append(ComposerParts.label(L10n.string("The original's files go with it."), size: look.fileSize,
                                                            weight: 400))
        }
        let hasFiles = attachments.children.size > 0
        if hasFiles {
            let line = SidePanelParts.rule()
            line.margin = Thickness(left: 0, top: look.isDesign ? 2 : 4, right: 0, bottom: 0)
            attachments.children.append(line)
        }
        ConnectorSetupParts.show(attachments, when: hasFiles)
    }

    private func chooseFiles() {
        guard let id = window.composition?.id else { return }
        Task { [window, windowHandle] in
            guard let urls = await WindowsFolderPicker.chooseItems(window: windowHandle(), title: L10n.string("Attach files…"),
                                                                   folders: false),
                  let composition = window.composition, composition.id == id else { return }
            let chosen = composition.attachments
            window.composition?.attachments = chosen + urls.filter { !chosen.contains($0) }
        }
    }
}
