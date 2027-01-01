import UWP
import WinUI

@MainActor
enum RequestParts {
    enum Look { case waiting, answered, plain }

    static func dress(_ view: Border, as look: Look, radius: Double = WindowsTheme.panelCornerRadius) {
        let isWaiting = look == .waiting, isAnswered = look == .answered
        let line: Double = isWaiting ? 1 : 0, side: Double = isAnswered ? 16 : 0, end: Double = isAnswered ? 12 : 0
        view.background = isWaiting ? WindowsTheme.requestPanelFill.brush : isAnswered ? WindowsTheme.subtleFill.brush : nil
        view.borderBrush = isWaiting ? WindowsTheme.strongSeparator.brush : nil
        view.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        view.cornerRadius = ConversationStyle.corners(radius)
        view.padding = Thickness(left: side, top: end, right: side, bottom: end)
    }

    static func outcomeLine(_ glyph: String, _ words: String) -> Grid {
        let label = ConversationStyle.text(words, size: ConversationStyle.calloutSize, tone: .secondary, wraps: false)
        let mark = ConversationStyle.icon(glyph, size: 13)
        let line = ConversationStyle.marked(mark, label, spacing: 6)
        mark.verticalAlignment = .center
        return line
    }

    static func box(_ content: UIElement? = nil, isOnPanel: Bool = true, side: Double = 12) -> Border {
        let box = Border()
        box.background = (isOnPanel ? WindowsTheme.elevated : WindowsTheme.subtleFill).brush
        box.cornerRadius = ConversationStyle.corners(8)
        if isOnPanel {
            box.borderBrush = WindowsTheme.separator.brush
            box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        }
        box.padding = Thickness(left: side, top: 12, right: side, bottom: 12)
        box.child = content
        return box
    }

    static func code(_ words: String) -> Border {
        let block = ConversationStyle.text(words, size: ConversationStyle.smallCodeSize)
        block.fontFamily = ConversationStyle.codeFont()
        WholeWords.offerCopy(on: block)
        guard isLong(words) else { return box(block) }
        let scroller = ScrollViewer()
        scroller.maxHeight = ConversationWorkLines.outputHeight
        scroller.margin = Thickness(left: 0, top: 0, right: -8, bottom: 0)
        block.margin = Thickness(left: 0, top: 0, right: 8, bottom: 0)
        scroller.content = block
        return box(scroller)
    }

    static func isLong(_ words: String) -> Bool {
        TranscriptCodeWindow(words, lineLimit: 12, characterLimit: 2_400).isTruncated
    }

    static func button(_ title: String, key: String? = nil, isPrimary: Bool, look: RequestLook = .plain,
                       action: @escaping @MainActor () -> Void) -> Button {
        let once: @MainActor () -> Void = { PressOnce.act(action) }
        guard !look.isDesign else { return RequestDesignParts.button(title, key: key, isPrimary: isPrimary, action: once) }
        let button = isPrimary ? ConversationStyle.primaryButton(title, action: once)
            : ConversationStyle.grayButton(title, action: once)
        if !isPrimary { size(button) }
        button.content = label(title, key: key, isPrimary: isPrimary)
        try? ToolTipService.setToolTip(button, key.map { "\(title) (\($0))" } ?? title)
        return button
    }

    static func size(_ button: ContentControl) {
        button.fontSize = ConversationStyle.calloutSize
        button.minHeight = 24
        button.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
        button.cornerRadius = ConversationStyle.corners(6)
    }

    private static let keyLineOnPrimary = ThemeColor(light: .paper(0.3), dark: .rgba(0.12, 0.12, 0.12, 0.3),
                                                    design: { DesignColor($0.onAccent.rgb, 0.3) })

    private static func label(_ title: String, key: String?, isPrimary: Bool) -> FrameworkElement {
        let words = TextBlock()
        words.text = title
        words.textTrimming = .characterEllipsis
        words.verticalAlignment = .center
        guard let key else { return words }
        let keyWords = TextBlock()
        keyWords.text = key
        keyWords.fontSize = ConversationStyle.captionSize
        keyWords.fontWeight = UWP.FontWeight(weight: 500)
        let cap = Border()
        cap.child = keyWords
        cap.cornerRadius = ConversationStyle.corners(4)
        cap.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        cap.borderBrush = (isPrimary ? keyLineOnPrimary : WindowsTheme.tertiaryText).brush
        cap.padding = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        cap.verticalAlignment = .center
        cap.opacity = 0.85
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(cap, 1)
        row.children.append(words)
        row.children.append(cap)
        return row
    }

    static let keyGap: Double = 7

    static func label(_ title: String, key: String?) -> FrameworkElement {
        let words = TextBlock()
        words.text = title
        words.textTrimming = .characterEllipsis
        words.verticalAlignment = .center
        guard let key else { return words }
        let keyWords = TextBlock()
        keyWords.text = key
        keyWords.fontWeight = UWP.FontWeight(weight: 500)
        keyWords.opacity = 0.8
        keyWords.margin = Thickness(left: keyGap, top: 0, right: 0, bottom: 0)
        keyWords.verticalAlignment = .center
        try? AutomationProperties.setAccessibilityView(keyWords, .raw)
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(keyWords, 1)
        row.children.append(words)
        row.children.append(keyWords)
        return row
    }

    static func key(of button: ContentControl) -> FrameworkElement? {
        guard let row = button.content as? Grid, row.children.size > 1 else { return nil }
        return row.children.getAt(1) as? FrameworkElement
    }

    static func takeLines(in field: TextBox, showing text: String, enter: (@MainActor () -> Void)? = nil) {
        field.acceptsReturn = true
        field.textWrapping = .wrap
        field.maxHeight = (90 * TextScale.shared.value.ratio(ConversationStyle.calloutSize)).rounded()
        try? ScrollViewer.setVerticalScrollBarVisibility(field, .auto)
        field.text = text
        HeldKeys.repeats(in: field)
        guard let enter else { return }
        field.previewKeyDown.addHandler { _, args in
            guard let args, args.key == .enter, !TaskKeys.isShiftDown else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown { enter() }
        }
    }

    static func styleField(_ field: WinUI.Control, look: RequestLook = .plain) {
        let resources = field.resources
        let fill = look.isDesign ? WindowsTheme.well : WindowsTheme.input
        let rest = look.isDesign ? WindowsTheme.quietEdge : WindowsTheme.strongSeparator
        for state in ["", "PointerOver", "Focused", "Disabled"] {
            let line = look.isDesign ? RequestDesignParts.fieldLine(state) ?? rest
                : state == "Focused" ? WindowsTheme.composerFocusBorder : rest
            _ = resources?.insert("TextControlBackground" + state, fill.brush)
            _ = resources?.insert("TextControlBorderBrush" + state, line.brush)
            _ = resources?.insert("TextControlPlaceholderForeground" + state, WindowsTheme.tertiaryText.brush)
        }
        field.background = fill.brush
        field.borderBrush = rest.brush
        field.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        field.cornerRadius = ConversationStyle.corners(look.isDesign ? Double(DesignRadiusMetrics.row) : 8)
        field.padding = Thickness(left: 11, top: 7, right: 11, bottom: 7)
        field.fontSize = ConversationStyle.calloutSize
        field.minHeight = 0
    }

    static func fieldRow(_ mark: WinUI.Control, _ field: WinUI.Control) -> Grid {
        ComposerParts.styleBare(field)
        field.fontSize = ConversationStyle.calloutSize
        field.minHeight = 0
        field.margin = Thickness(left: -8, top: 7, right: 0, bottom: 7)
        let row = ConversationStyle.marked(mark, field, spacing: 8)
        field.verticalAlignment = .top
        return row
    }

    static func optionLabel(_ option: PermissionQuestionOption, isRecommended: Bool = false) -> (view: StackPanel, title: TextBlock) {
        let title = ConversationStyle.prose(option.label, size: ConversationStyle.calloutSize, selectable: false)
        let label = StackPanel()
        label.spacing = 3
        label.margin = Thickness(left: 0, top: 0, right: 0, bottom: 7)
        if isRecommended {
            let mark = Run()
            mark.text = "  " + L10n.string("Recommended")
            mark.fontSize = ConversationStyle.captionSize
            mark.fontWeight = UWP.FontWeight(weight: 400)
            mark.foreground = WindowsTheme.secondaryText.brush
            title.inlines.append(mark)
        }
        label.children.append(title)
        if let description = option.description, !description.isEmpty {
            label.children.append(ConversationStyle.prose(description, size: ConversationStyle.captionSize, tone: .secondary,
                                                          selectable: false))
        }
        return (label, title)
    }

    static func texts() -> FindableTexts {
        let texts = FindableTexts()
        texts.menu = MessageTextMenu { "" }
        return texts
    }

    static func questionSummary(_ steps: [ConversationQuestionStep], answers: [String: ConversationQuestionAnswer]?,
                                links: ConversationLinks = ConversationLinks(), texts: FindableTexts? = nil) -> StackPanel {
        let list = StackPanel()
        list.spacing = 12
        for (index, step) in steps.enumerated() {
            let block = StackPanel()
            block.spacing = 4
            let question = step.text ?? step.header ?? L10n.string("Question")
            let words = ConversationStyle.prose(question, size: ConversationStyle.captionSize, tone: .secondary)
            texts?.add(words, at: .block([2 * index]), showing: question)
            block.children.append(words)
            if let answers {
                let answer = answerLine(answers[step.id], isSecret: step.isSecret)
                texts?.add(answer.words, at: .block([2 * index + 1]), showing: answer.text)
                block.children.append(answer.line)
            }
            if let preview = step.preview(for: answers?[step.id]) {
                list.children.append(QuestionPreview.answered(block, preview: box(MarkdownView.element(preview, links: links))))
            } else {
                list.children.append(block)
            }
        }
        return list
    }

    private static func answerLine(_ answer: ConversationQuestionAnswer?, isSecret: Bool)
        -> (line: Grid, words: TextBlock, text: String) {
        let given = answer.flatMap { $0.values.isEmpty ? nil : $0.text(isSecret: isSecret) }
        let text = given ?? L10n.string("Not answered")
        let words = ConversationStyle.prose(text, size: ConversationStyle.calloutSize, tone: given == nil ? .secondary : .primary)
        if given != nil { words.fontWeight = UWP.FontWeight(weight: 500) }
        let mark = ConversationStyle.icon(given == nil ? "\u{E738}" : ConversationStyle.Glyph.check, size: 12,
                                          brush: (given == nil ? WindowsTheme.secondaryText : WindowsTheme.accent).brush)
        let line = ConversationStyle.marked(mark, words, spacing: 6)
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        return (line, words, text)
    }
}
