import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class FeedbackDialog {
    private static var shown: FeedbackDialog?
    private static var left: PrivateFeedbackForm?
    private static let width: Double = 420

    private let form: PrivateFeedbackForm
    private let log = QAEventLog.shared
    private let dialog = ContentDialog()
    private let editor = StackPanel()
    private lazy var page = ConnectorSetupParts.scrolling(editor)
    private let note = TextBox()
    private let email = TextBox()
    private let summarySwitch = CheckBox()
    private let summary = ConversationStyle.prose("", size: ConversationStyle.captionSize, tone: .secondary)
    private let tooLong = FeedbackDialog.problem()
    private let badEmail = FeedbackDialog.problem(L10n.string("Enter an email address, or leave it empty."))
    private let status = ConversationStyle.prose("", size: ConversationStyle.captionSize, tone: .secondary)
    private let sending = ConversationStyle.spinner(size: 14)
    private lazy var statusRow = ConversationStyle.marked(sending, status, spacing: 0)
    private var reads = 0
    private var discards = false
    private var window: UInt64 = 0

    static func open(_ context: PrivateFeedbackContext, from owner: FrameworkElement) {
        if let shown { return WindowsForeground.showAndBring(shown.window) }
        let form = PrivateFeedbackForm(context: context, client: .live)
        if let left { form.takeUp(left) }
        left = nil
        let feedback = FeedbackDialog(form: form)
        shown = feedback
        feedback.show(in: owner)
    }

    static func windowEnds(_ window: UInt64) {
        guard let shown, shown.window == window else { return }
        shown.form.cancelSending()
        if shown.form.hasUnsentNote { left = shown.form }
        Self.shown = nil
    }

    static func link(_ open: @escaping @MainActor (HyperlinkButton) -> Void) -> HyperlinkButton {
        let link = HyperlinkButton()
        link.content = L10n.string("Send problem report")
        link.fontSize = 12
        link.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        link.click.addHandler { sender, _ in (sender as? HyperlinkButton).map(open) }
        HoverHint.show(L10n.string("Tell the Yardlet team privately what happened"), on: link)
        return link
    }

    private init(form: PrivateFeedbackForm) {
        self.form = form
        makeEditor()
    }

    private static func problem(_ words: String = "") -> TextBlock {
        let block = ConversationStyle.prose(words, size: ConversationStyle.captionSize)
        block.foreground = ConversationStyle.red.solid.brush
        block.visibility = .collapsed
        return block
    }

    private func show(in owner: FrameworkElement) {
        window = TaskKeys.window(of: owner) ?? 0
        dialog.place(over: owner.xamlRoot)
        editor.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        dialog.primaryButtonClick.addHandler { [weak self] _, args in self?.primaryPressed(args) }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.mayClose() == false { args?.cancel = true }
        }
        follow()
        log.write("feedback: shown for \(form.context.surface.rawValue)")
        Task {
            _ = await DialogLeaving.answer(of: dialog) { [form] in form.hasUnsentNote }
            form.cancelSending()
            if Self.shown === self { Self.shown = nil }
            log.write("feedback: closed")
        }
    }

    private func makeEditor() {
        editor.spacing = 8
        let question = L10n.string("Where did you get stuck, or what bothered you?")
        note.placeholderText = question
        note.acceptsReturn = true
        HeldKeys.repeats(in: note)
        note.textWrapping = .wrap
        note.height = 130
        note.text = form.message
        try? AutomationProperties.setName(note, question)
        note.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        DroppedWords.take(on: note)
        note.loaded.addHandler { sender, _ in _ = try? (sender as? TextBox)?.focus(.programmatic) }
        let address = L10n.string("Email for a reply (optional)")
        email.placeholderText = address
        email.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        email.text = form.email
        DroppedWords.take(on: email)
        try? AutomationProperties.setName(email, address)
        email.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        for element in [note, tooLong, email, Self.caption("Leave blank to send anonymously without a reply."),
                        badEmail] as [UIElement] {
            editor.children.append(element)
        }
        if let words = form.context.errorSummary {
            summarySwitch.content = L10n.string("Include error summary")
            summarySwitch.isChecked = form.includesErrorSummary
            summarySwitch.checked.addHandler { [weak self] _, _ in self?.form.includesErrorSummary = true }
            summarySwitch.unchecked.addHandler { [weak self] _, _ in self?.form.includesErrorSummary = false }
            WholeWords.show(words, in: summary)
            editor.children.append(summarySwitch)
            editor.children.append(summary)
        }
        makeIncluded()
        sending.margin = Thickness(left: 0, top: 1, right: 6, bottom: 0)
        editor.children.append(statusRow)
        editor.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let press = TaskKeys.terminalPress(args.key.rawValue), press.control,
                  press.key == UWP.VirtualKey.enter.rawValue else { return }
            self.typed()
            guard self.form.canSend else { return }
            args.handled = true
            self.send()
        }
    }

    private func makeIncluded() {
        let heading = ConversationStyle.prose(L10n.string("Sent privately to the Yardlet team, with:"),
                                              size: ConversationStyle.captionSize, tone: .secondary)
        heading.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        editor.children.append(heading)
        let lines = Grid()
        lines.columnSpacing = 12
        lines.rowSpacing = 3
        lines.margin = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        SidebarStyle.columns(lines, [SidebarStyle.auto, SidebarStyle.star])
        for (index, line) in form.context.includedLines.enumerated() {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            lines.rowDefinitions.append(row)
            let label = ConversationStyle.prose(line.label, size: ConversationStyle.captionSize, tone: .secondary)
            let value = ConversationStyle.prose(line.value, size: ConversationStyle.captionSize)
            for (column, block) in [label, value].enumerated() {
                try? Grid.setRow(block, Int32(index))
                try? Grid.setColumn(block, Int32(column))
                lines.children.append(block)
            }
        }
        editor.children.append(lines)
        editor.children.append(Self.caption("Conversations, file paths, accounts, logs and screenshots are not included."))
    }

    private static func caption(_ words: String) -> TextBlock {
        ConversationStyle.prose(L10n.string(words), size: ConversationStyle.captionSize, tone: .secondary)
    }

    static func lines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private func follow() {
        reads += 1
        let read = reads
        withObservationTracking(draw) { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
    }

    private func draw() {
        let state = form.state, asks = form.confirmsDiscard, canSend = form.canSend
        let wasSending = sending.visibility == .visible
        WholeWords.show(L10n.format("Use %@ characters or fewer for your note.", form.messageLimit.formatted()), in: tooLong)
        tooLong.visibility = form.isTooLong ? .visible : .collapsed
        badEmail.visibility = form.emailIsValid ? .collapsed : .visible
        summary.visibility = form.includesErrorSummary ? .visible : .collapsed
        for field in [note, email, summarySwitch] as [Control] { field.isEnabled = state != .sending }
        switch state {
        case .sending: showStatus(L10n.string("Sending…"), failed: false)
        case let .failed(reason):
            showStatus(reason, failed: true)
            guard wasSending else { break }
            if WindowKeyboard.mayMove(in: note) { _ = try? note.focus(.programmatic) }
            try? statusRow.startBringIntoView()
        case .editing, .sent: showStatus("", failed: false)
        }
        if state == .sent {
            show(title: heading, L10n.string("Feedback sent. Thank you."), primary: "", close: "Done")
            if wasSending { focusDone() }
        } else if asks {
            show(title: L10n.string("Discard this note?"), L10n.string("What you wrote will not be sent."),
                 primary: "Discard", close: "Keep Editing")
        } else {
            let isRetry = if case .failed = state { true } else { false }
            show(title: heading, nil, primary: isRetry ? "Send Again" : "Send", close: state == .sending ? "" : "Cancel")
            dialog.isPrimaryButtonEnabled = canSend
            dialog.defaultButton = .primary
        }
    }

    private func focusDone() {
        Task { [dialog] in
            try? dialog.updateLayout()
            guard WindowKeyboard.mayMove(in: dialog) else { return }
            _ = try? (DialogScale.part("CloseButton", of: dialog, depth: 12) as? Button)?.focus(.programmatic)
        }
    }

    private var heading: String {
        L10n.string(form.context.kind == .problem ? "Send Problem Report" : "Send Feedback")
    }

    private func show(title: String, _ words: String?, primary: String, close: String) {
        dialog.title = title
        dialog.keepWordsWhole()
        dialog.primaryButtonText = primary.isEmpty ? "" : L10n.string(primary)
        dialog.closeButtonText = close.isEmpty ? "" : L10n.string(close)
        dialog.isPrimaryButtonEnabled = true
        dialog.defaultButton = .close
        guard let words else {
            guard !showsEditor else { return }
            showsEditor = true
            dialog.content = page
            return
        }
        showsEditor = false
        let line = form.state == .sent ? Self.sentLine(words) : ConversationStyle.prose(words)
        line.width = editor.width
        dialog.content = line
    }

    private static func sentLine(_ words: String) -> FrameworkElement {
        let mark = ConversationStyle.icon("\u{E930}", size: 16, brush: ConversationStyle.green.solid.brush)
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        let line = ConversationStyle.marked(mark, ConversationStyle.prose(words, tone: .secondary), spacing: 8)
        line.margin = Thickness(left: 0, top: 24, right: 0, bottom: 24)
        return line
    }

    private var showsEditor = false

    private func showStatus(_ words: String, failed: Bool) {
        WholeWords.show(words, in: status)
        status.foreground = failed ? ConversationStyle.red.solid.brush : WindowsTheme.secondaryText.brush
        ConnectorSetupParts.show(statusRow, when: !words.isEmpty)
        ConnectorSetupParts.show(sending, when: form.state == .sending)
    }

    private func primaryPressed(_ args: ContentDialogButtonClickEventArgs?) {
        if form.confirmsDiscard {
            discards = true
        } else {
            args?.cancel = true
            send()
        }
    }

    private func typed() {
        let message = Self.lines(note.text)
        if form.message != message { form.message = message }
        if form.email != email.text { form.email = email.text }
    }

    private func send() {
        typed()
        guard form.canSend else { return }
        log.write("feedback: sending")
        form.startSending()
    }

    private func mayClose() -> Bool {
        if discards || form.state == .sent { return true }
        if form.confirmsDiscard {
            form.confirmsDiscard = false
            return false
        }
        return form.mayClose()
    }
}
