import Foundation
import UWP
import WinUI

@MainActor
enum ConversationMessages {
    struct Sender {
        let link: URL
        let links: ConversationLinks
    }

    static func sent(_ item: ConversationItem, text: String, images: [TranscriptImageAttachment],
                     edit: (@MainActor () -> Void)? = nil, more: [UIElement] = [],
                     texts: FindableTexts? = nil, sender: Sender? = nil, from: TaskMessageSender? = nil,
                     links: ConversationLinks = ConversationLinks(), choices: ConversationDisclosureChoices? = nil) -> UIElement {
        let fold = Fold(choices: choices, key: "sent:" + item.id)
        if let notice = item.backgroundTaskNotice {
            let words = ConversationStyle.prose(notice.summary, size: ConversationStyle.calloutSize, tone: .secondary)
            texts?.add(words, at: .text, showing: notice.summary)
            let line = ConversationStyle.line(ConversationStyle.icon(ConversationStyle.Glyph.gear, size: 12), words)
            try? AutomationProperties.setName(line, L10n.string("Background task"))
            return line
        }
        if item.isSystemNotice {
            let words = ConversationStyle.prose(text, size: ConversationStyle.calloutSize, tone: .secondary)
            texts?.add(words, at: .text, showing: text)
            let line = ConversationStyle.line(ConversationStyle.icon(ConversationStyle.Glyph.info, size: 12), words)
            try? AutomationProperties.setName(line, L10n.string("Yardlet notice"))
            return line
        }
        if let message = item.taskMessage {
            if let from { return TaskMessageView.view(message, text: text, from: from, opens: sender, texts: texts, fold: fold) }
            let stack = StackPanel()
            stack.spacing = 4
            let label = ConversationStyle.row([
                ConversationStyle.icon(ConversationStyle.Glyph.message, size: 11),
                MiddleLabel(message.senderLabel, size: ConversationStyle.captionSize, weight: 400,
                            offersWhole: sender == nil).view
            ], shortening: 1, spacing: 4)
            if let sender {
                stack.children.append(senderButton(label, of: message, to: sender))
            } else {
                label.margin = Thickness(left: 4, top: 2, right: 4, bottom: 2)
                stack.children.append(label)
            }
            stack.children.append(received(text, clip: .sentMessage, texts: texts, fold: fold))
            for quote in message.quotes { stack.children.append(quoted(quote)) }
            try? AutomationProperties.setName(stack, message.senderLabel)
            return stack
        }
        return bubble(text, images: images, attachments: item.promptAttachments, clip: .sentMessage, label: nil,
                      accessibleName: L10n.string("You"), sentAt: item.recordedAt, edit: edit, more: more, texts: texts,
                      links: links, fold: fold)
    }

    private static func senderButton(_ label: UIElement, of message: TaskMessage, to sender: Sender) -> Button {
        let (link, links) = (sender.link, sender.links)
        let button = ConversationStyle.plainButton(label, name: message.senderLabel) { links.open(link) }
        button.padding = Thickness(left: 4, top: 2, right: 4, bottom: 2)
        try? ToolTipService.setToolTip(button, L10n.string("Open the task that sent this message"))
        try? AutomationProperties.setHelpText(button, L10n.string("Opens the task that sent this message"))
        button.contextFlyout = links.menu(for: link, text: message.senderName ?? "")
        return button
    }

    static func scheduled(_ message: ConversationScheduledTaskMessage, id: String, sentAt: Date? = nil,
                          texts: FindableTexts? = nil, choices: ConversationDisclosureChoices? = nil) -> UIElement {
        let fold = Fold(choices: choices, key: "sent:" + id)
        if let kind = message.claudeSchedule {
            let stack = StackPanel()
            stack.spacing = 4
            stack.children.append(scheduleLabel(kind.label))
            if !message.instructions.isEmpty {
                stack.children.append(received(message.instructions, clip: .scheduledTaskMessage, texts: texts,
                                               fold: fold))
            }
            try? AutomationProperties.setName(stack, kind.label)
            return stack
        }
        return bubble(message.instructions, images: [], clip: .scheduledTaskMessage,
                      label: scheduleLabel(L10n.string("Sent by scheduled task")),
                      accessibleName: L10n.string("Scheduled task"), sentAt: sentAt, texts: texts, fold: fold)
    }

    private static func bubble(_ text: String, images: [TranscriptImageAttachment],
                               attachments: CodexPromptAttachments? = nil, clip: ConversationMessageClip,
                               label: UIElement?, accessibleName: String, sentAt: Date?,
                               edit: (@MainActor () -> Void)? = nil, more: [UIElement] = [],
                               texts: FindableTexts? = nil, links: ConversationLinks = ConversationLinks(),
                               fold: Fold) -> UIElement {
        let column = StackPanel()
        column.spacing = 6
        column.margin = Thickness(left: ConversationStyle.sentMessageLeadingSpace, top: 0, right: 0, bottom: 0)
        if let label {
            if let element = label as? FrameworkElement { element.horizontalAlignment = .right }
            column.children.append(label)
        }
        if !images.isEmpty { column.children.append(ConversationImages.sent(images)) }
        let chips = attachments?.chips(imagePaths: images.compactMap { image in
            image.url.flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
        }) ?? []
        if !chips.isEmpty { column.children.append(SentAttachmentChips.view(chips, links: links)) }
        if !text.isEmpty || images.isEmpty && chips.isEmpty && clip != .scheduledTaskMessage {
            let bubble = Border()
            ConversationStyle.dressSurface(bubble, fill: WindowsTheme.userBubbleFill, edge: ConversationStyle.surfaceEdge,
                                           radius: ConversationStyle.sentBubbleCornerRadius)
            bubble.padding = ConversationStyle.sentBubblePadding
            bubble.maxWidth = ConversationStyle.sentBubbleMaximumWidth
            bubble.horizontalAlignment = .right
            bubble.child = clipped(text, clip: clip, texts: texts, choice: fold)
            column.children.append(bubble)
        }
        if let modes = attachments?.modeTitles, !modes.isEmpty { column.children.append(SentAttachmentChips.modes(modes)) }
        let area = Grid()
        area.background = ConversationStyle.clear.brush
        area.children.append(column)
        let time = sentAt.map { MessageTimeLabel($0) }
        var actions: [UIElement] = time.map { [$0.view] } ?? []
        if !text.isEmpty { actions.append(ConversationStyle.copyButton(L10n.string("Copy message")) { text }) }
        if let edit {
            actions.append(ConversationStyle.actionButton(L10n.string("Edit message"), glyph: ConversationStyle.Glyph.edit,
                                                          action: edit))
        }
        actions += more
        if !actions.isEmpty {
            let row = ConversationStyle.row(actions, spacing: 6)
            row.horizontalAlignment = .right
            row.margin = Thickness(left: 0, top: 0, right: -4, bottom: 0)
            time?.view.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
            column.children.append(row)
            ConversationStyle.fitLabels(of: row, in: area, beside: ConversationStyle.sentMessageLeadingSpace)
            ConversationStyle.revealOnHover(row, in: area, time: time)
        }
        try? AutomationProperties.setName(area, accessibleName)
        return area
    }

    private static let receivedFill = ThemeColor(light: .ink(0.021), dark: .paper(0.021), design: \.subtle)

    private static func received(_ text: String, clip: ConversationMessageClip, texts: FindableTexts?,
                                 fold: Fold) -> UIElement {
        let box = Border()
        ConversationStyle.dressSurface(box, fill: receivedFill, edge: ConversationStyle.surfaceEdge,
                                       radius: ConversationStyle.sentBubbleCornerRadius)
        box.padding = ConversationStyle.sentBubblePadding
        box.child = clipped(text, clip: clip, texts: texts, choice: fold)
        return HoverCopy.over(box, [HoverCopy(title: L10n.string("Copy message")) { text }])
    }

    static func quoted(_ quote: TaskMessage.Quote) -> UIElement {
        let words = StackPanel()
        let isDesign = ConversationStyle.look.isDesign
        words.spacing = isDesign ? 3 : 2
        words.children.append(ConversationStyle.prose(quote.text))
        words.children.append(ConversationStyle.prose(quote.label, size: ConversationStyle.captionSize, tone: .secondary))
        let bar = Border()
        bar.borderBrush = WindowsTheme.separator.brush
        bar.borderThickness = Thickness(left: 2, top: 0, right: 0, bottom: 0)
        bar.padding = Thickness(left: isDesign ? 9 : 8, top: 0, right: 0, bottom: 0)
        bar.margin = Thickness(left: isDesign ? 2 : 4, top: isDesign ? 0 : 2, right: 0, bottom: 0)
        bar.child = words
        return bar
    }

    private static func scheduleLabel(_ text: String) -> UIElement {
        let label = ConversationStyle.row([
            ConversationStyle.icon(ConversationStyle.Glyph.clock, size: 11),
            MiddleLabel(text, size: ConversationStyle.captionSize, weight: 400).view
        ], shortening: 1, spacing: 4)
        label.margin = Thickness(left: 4, top: 2, right: 4, bottom: 2)
        return label
    }

    static func clipped(_ text: String, clip: ConversationMessageClip, lines: Int? = nil, texts: FindableTexts?,
                        choice: Fold) -> UIElement {
        let words = ConversationStyle.text(text)
        words.lineHeight = ConversationStyle.proseLineHeight(ConversationStyle.bodySize)
        words.margin = Thickness(left: 0, top: 0, right: 0, bottom: -ConversationStyle.spaceBelow())
        let prefix = clip.prefix(of: text)
        let stack = StackPanel()
        stack.spacing = 6
        stack.children.append(words)
        let isTold = lines != nil
        let label = ConversationStyle.text("", size: isTold ? Double(DesignTypeMetrics.control) : ConversationStyle.bodySize,
                                           tone: .secondary, selectable: false, wraps: false)
        if isTold { label.fontWeight = UWP.FontWeight(weight: 500) }
        let less = isTold ? L10n.string("Show less") : L10n.string("Show less of a sent message")
        let chevron = ConversationStyle.icon(ConversationStyle.Glyph.chevronDown, size: 9)
        let toggle = HyperlinkButton()
        toggle.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        toggle.content = isTold ? label : ConversationStyle.row([label, chevron], shortening: 0, spacing: 4)
        try? AutomationProperties.setLabeledBy(toggle, label)
        toggle.visibility = prefix.isWhole && !choice.isOpen ? .collapsed : .visible
        stack.children.append(toggle)
        let state = ClipState()
        let fold = { (folded: Bool) in
            state.isFolded = folded
            WholeWords.show(folded ? prefix.text : text, in: words)
            words.maxLines = folded ? Int32(lines ?? clip.lineCount) : 0
            words.textTrimming = folded ? .characterEllipsis : .none
            label.text = folded ? L10n.string("Show more") : less
            chevron.glyph = folded ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronUp
        }
        fold(!choice.isOpen)
        if texts == nil { WholeWords.offerCopy(on: words) }
        texts?.add(words, at: .text, showing: state.isFolded ? prefix.text : text) {
            if state.isFolded, !prefix.isWhole || words.isTextTrimmed {
                fold(false)
                choice.record(isOpen: true)
            }
        }
        let redraw = { [weak texts] in texts?.redraw() }
        toggle.click.addHandler { _, _ in
            fold(!state.isFolded)
            choice.record(isOpen: !state.isFolded)
            _ = redraw()
        }
        words.isTextTrimmedChanged.addHandler { sender, _ in
            guard let sender, state.isFolded, prefix.isWhole else { return }
            (sender.parent as? StackPanel)?.children.getAt(1)?.visibility = sender.isTextTrimmed ? .visible : .collapsed
        }
        return stack
    }

    private final class ClipState {
        var isFolded = true
    }

    @MainActor
    struct Fold {
        let choices: ConversationDisclosureChoices?
        let key: String

        var isOpen: Bool { choices?.choice(key) == true }

        func record(isOpen: Bool) { choices?.record(key, isOpen: isOpen) }
    }

    static func cardButton(_ title: String, isMain: Bool = false, action: @escaping @MainActor () -> Void) -> Button {
        guard !ConversationStyle.look.isDesign else {
            return DesignParts.button(title, as: isMain ? .primary : .plain, size: .small, action: action)
        }
        return isMain ? ConversationStyle.prominentButton(title, action: action) : ConversationStyle.grayButton(title, action: action)
    }

    static func errorCard(_ error: ConversationTurnError, harness: HarnessKind, retry: (@MainActor () -> Void)?,
                          holdRetry: (@MainActor (WaitingButton) -> Void)? = nil,
                          editRequest: (@MainActor () -> Void)? = nil, showHarnessSettings: (@MainActor () -> Void)? = nil,
                          signIn: SignInRow?, continueElsewhere: (@MainActor () -> Void)? = nil,
                          otherAccount: String? = nil, switchError: String? = nil, movingAccount: String? = nil,
                          unarchive: (@MainActor () async -> Void)? = nil,
                          links: ConversationLinks = ConversationLinks(),
                          surface: PrivateFeedbackContext.Surface = .localTask) -> UIElement {
        let title = TranscriptRecoveryProjection.errorCardTitle(error.title, message: error.message, harness: harness)
        let heading = ConversationStyle.prose(title, size: ConversationStyle.calloutSize, semibold: true)
        let summary = ConversationStyle.prose(TranscriptRecoveryProjection.errorCardSummary(error.message, harness: harness),
                                              size: ConversationStyle.calloutSize, tone: .secondary)
        let words = StackPanel()
        words.spacing = 5
        words.children.append(heading)
        words.children.append(summary)
        let mark = ConversationStyle.icon(ConversationStyle.Glyph.warning, size: 15, brush: ConversationStyle.red.solid.brush)
        mark.margin = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        let card = StackPanel()
        card.spacing = 10
        card.children.append(ConversationStyle.marked(mark, words))
        let settings = showHarnessSettings.map { cardButton(L10n.string("Harness settings"), action: $0) }
        let signInButtons = signIn?.place(in: card, insteadOf: settings) ?? []
        var buttons: [FrameworkElement] = []
        if let continueElsewhere {
            let button = cardButton(L10n.string("Continue with another account"), action: continueElsewhere)
            if let otherAccount { HoverHint.show(L10n.format("Continue with %@", otherAccount), on: button) }
            buttons.append(button)
        }
        if let unarchive {
            let button = cardButton(L10n.string("Unarchive")) {}
            button.click.addHandler { sender, _ in
                guard let button = sender as? Button, !PressUnderWay.isUnderWay(button) else { return }
                PressUnderWay.show(true, on: button)
                Task { @MainActor in
                    await unarchive()
                    PressUnderWay.show(false, on: button)
                }
            }
            buttons.append(button)
        }
        buttons += signInButtons
        if let retry {
            let button = cardButton(L10n.string("Retry"), action: retry)
            if let holdRetry {
                let held = WaitingButton(button)
                holdRetry(held)
                buttons.append(held.view)
            } else {
                buttons.append(button)
            }
        }
        if let editRequest {
            let edit = cardButton(L10n.string("Edit request"), action: editRequest)
            HoverHint.show(L10n.string("Restore this request to the composer without sending"), on: edit)
            buttons.append(edit)
        }
        if let settings { buttons.append(settings) }
        let report = cardButton(L10n.string("Send problem report")) {}
        report.click.addHandler { sender, _ in
            guard let button = sender as? Button else { return }
            let kind = PrivateFeedbackContext.failureKind(of: error.message, isRecoverable: error.isRecoverable, harness: harness)
            FeedbackDialog.open(.problem(surface: surface, harness: harness, failure: .init(kind: kind), message: error.message),
                                from: button)
        }
        HoverHint.show(L10n.string("Tell the Yardlet team privately what happened"), on: report)
        buttons.append(report)
        if let movingAccount {
            card.children.append(ConversationStyle.prose(movingAccount, size: ConversationStyle.calloutSize))
        }
        card.children.append(WrappingRow(spacing: 8, buttons).view)
        if let page = ProviderSignIn.billingPage(in: error.message, harness: harness) {
            card.children.append(links.text(ProviderSignIn.shownAddress(of: page), to: page,
                                            size: ConversationStyle.calloutSize, color: WindowsTheme.accentText))
        }
        if let switchError, ProviderSignIn.needsSubscriptionPayment(error.message, harness: harness) {
            card.children.append(ConversationStyle.prose(switchError, size: ConversationStyle.captionSize, tone: .secondary))
        }
        card.children.append(errorDetails(error, harness: [.home, .localTask].contains(surface) ? harness : nil))

        let frame = Border()
        ConversationStyle.dressNotice(frame, tint: ConversationStyle.red, fill: 0.035, line: 0.18, padding: 13)
        frame.child = card
        try? AutomationProperties.setName(frame, title)
        return frame
    }

    private static func errorDetails(_ error: ConversationTurnError, harness: HarnessKind?) -> UIElement {
        let title = L10n.string("Error details")
        let message = error.message
        let recoverable = error.isRecoverable
        return ConversationWorkLines.statusLine(
            words: [ConversationLineWords(verb: title)], phase: .completed, name: title,
            size: ConversationStyle.captionSize, startsOpen: false,
            detail: {
                let stack = StackPanel()
                stack.spacing = 10
                stack.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
                stack.children.append(ConversationStyle.prose(
                    L10n.string(recoverable ? "Action failed" : "Session failed"),
                    size: ConversationStyle.captionSize, tone: .secondary, semibold: true
                ))
                let scroller = ScrollViewer()
                scroller.maxHeight = 180
                scroller.content = ConversationWorkLines.outputWords(message)
                stack.children.append(scroller)
                var buttons: [FrameworkElement] = [ConversationStyle.copyButton(L10n.string("Copy error details")) { message }]
                if let harness {
                    buttons.append(ConversationStyle.actionButton(L10n.string("Report a Problem…"),
                                                                  glyph: ConversationStyle.Glyph.report) {
                        WindowsProblemReport.open(harness: harness, message: message)
                    })
                }
                stack.children.append(WrappingRow(spacing: 14, buttons).view)
                return stack
            }
        )
    }
}
