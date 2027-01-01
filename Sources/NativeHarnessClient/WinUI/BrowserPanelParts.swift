import Foundation
import UWP
import WinUI

@MainActor
enum BrowserPanelParts {
    static let toolSize: Double = 30
    static let narrowBar: Double = 420

    static func tool(_ glyph: String, _ name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 13, foreground: WindowsTheme.text, fill: nil,
                                              radius: toolSize / 2, side: toolSize)
        return button
    }

    static func useCodeFont(_ field: TextBox) {
        field.fontFamily = ConversationStyle.codeFont()
        field.fontSize = ConversationStyle.smallCodeSize
    }

    static func enable(_ button: Button, _ isEnabled: Bool, or leave: (@MainActor () -> Void)? = nil) {
        guard button.isEnabled != isEnabled else { return }
        if !isEnabled, button.focusState != .unfocused { leave?() }
        button.isEnabled = isEnabled
        (button.content as? FontIcon)?.foreground = (isEnabled ? WindowsTheme.text : WindowsTheme.tertiaryText).brush
    }

    static func append(_ bar: Border, named name: String, to stack: StackPanel) {
        for (index, control) in KeptKeyboard.controls(in: bar).enumerated() { KeptKeyboard.name(control, "\(name) \(index)") }
        stack.children.append(bar)
    }

    static func giveKeyboard(back held: KeptKeyboard?, in bars: StackPanel, orPage focusPage: @escaping @MainActor () -> Void) {
        guard let held, !held.returns(to: bars), !WindowKeyboard.waits(for: bars, focusPage) else { return }
        focusPage()
    }

    static func bar(_ glyph: String, color: ThemeColor = WindowsTheme.secondaryText, title: String? = nil, _ message: String? = nil,
                    tone: ConversationStyle.Tone = .primary, below: UIElement? = nil, isNarrow: Bool = false,
                    actions: [UIElement]) -> Border {
        let row = Grid()
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let icon = PasswordParts.mark(glyph, size: 13, color: color)
        icon.verticalAlignment = below == nil && (title == nil || message == nil) ? .center : .top
        row.children.append(icon)
        let words = StackPanel()
        words.spacing = 4
        words.verticalAlignment = .center
        if let title { words.children.append(ConversationStyle.prose(title, size: ConversationStyle.calloutSize, semibold: true)) }
        if let message { words.children.append(ConversationStyle.prose(message, size: ConversationStyle.calloutSize, tone: tone)) }
        if let below { words.children.append(below) }
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 6
        buttons.verticalAlignment = .center
        for action in actions { buttons.children.append(action) }
        if isNarrow {
            row.rowSpacing = 6
            for _ in 0..<2 {
                let line = RowDefinition()
                line.height = SidebarStyle.auto
                row.rowDefinitions.append(line)
            }
            buttons.horizontalAlignment = .right
            try? Grid.setRow(buttons, 1)
            try? Grid.setColumnSpan(buttons, 3)
        } else {
            try? Grid.setColumn(buttons, 2)
        }
        row.children.append(buttons)
        let bar = Border()
        bar.child = row
        bar.padding = Thickness(left: 10, top: 7, right: 8, bottom: 7)
        bar.background = WindowsTheme.subtleFill.brush
        bar.borderBrush = WindowsTheme.separator.brush
        bar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        try? AutomationProperties.setName(bar, [title, message].compactMap { $0 }.joined(separator: "\n"))
        return bar
    }

    static func handoff(_ reason: String, decline: @escaping @MainActor () -> Void,
                        done: @escaping @MainActor () -> Void) -> Border {
        bar("\u{E7C9}", color: WindowsTheme.text, title: L10n.string("The agent handed this tab to you"), reason, tone: .secondary,
            actions: [
                ConversationStyle.grayButton(L10n.string("Decline"), action: decline),
                ConversationStyle.prominentButton(L10n.string("I'm done"), action: done)
            ])
    }

    static func permission(_ question: String, answer: @escaping @MainActor (BrowserPermissionResult) -> Void) -> Border {
        bar("\u{E8D7}", question, actions: [
            ConversationStyle.grayButton(L10n.string("Block")) { answer(.block) },
            ConversationStyle.grayButton(L10n.string("Allow")) { answer(.allow) },
            closeButton { answer(.dismiss) }
        ])
    }

    static func closeButton(_ action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close"), size: 10,
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 6, side: 24)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func error(title: String, message: String, action: String, unsafeSite: (name: String, open: @MainActor () -> Void)? = nil,
                      _ perform: @escaping @MainActor () -> Void) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 9
        stack.verticalAlignment = .center
        stack.horizontalAlignment = .center
        stack.padding = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        stack.maxWidth = 508
        stack.children.append(ConversationStyle.icon(ConversationStyle.Glyph.warning, size: 20, brush: ConversationStyle.orange.solid.brush))
        let heading = ConversationStyle.prose(title, size: ConversationStyle.calloutSize, semibold: true)
        heading.textAlignment = .center
        stack.children.append(heading)
        let words = ConversationStyle.prose(message, size: ConversationStyle.captionSize, tone: .secondary)
        words.textAlignment = .center
        stack.children.append(words)
        var buttons = [ConversationStyle.grayButton(action, action: perform)]
        if let unsafeSite {
            buttons.append(ConversationStyle.grayButton(L10n.format("Proceed to %@ (unsafe)", unsafeSite.name), action: unsafeSite.open))
        }
        for button in buttons {
            button.horizontalAlignment = .center
            stack.children.append(button)
        }
        return covering(stack)
    }

    static func missingRuntime(_ retry: @escaping @MainActor () -> Void) -> StackPanel {
        let stack = SidePanelParts.emptyState(title: WebPageHostError.noRuntime.localizedDescription, detail: nil, glyph: "\u{E774}")
        let buttons = ConversationStyle.row([
            ConversationStyle.grayButton(L10n.string("Get WebView2 Runtime"), action: openRuntimePage),
            ConversationStyle.grayButton(L10n.string("Try again"), action: retry)
        ])
        buttons.horizontalAlignment = .center
        stack.children.append(buttons)
        return stack
    }

    static func openRuntimePage() {
        if let page = WebPageHost.runtimePage { WindowsBrowser.open(page) }
    }

    static func elsewhere(_ show: @escaping @MainActor () -> Void) -> UIElement {
        let words = ConversationStyle.prose(L10n.string("This page is open in another window."),
                                            size: ConversationStyle.calloutSize, tone: .secondary)
        words.textAlignment = .center
        let icon = ConversationStyle.icon("\u{E8A7}", size: 26), button = ConversationStyle.grayButton(L10n.string("Show Here"), action: show)
        let stack = StackPanel()
        stack.spacing = 12
        stack.verticalAlignment = .center
        stack.padding = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        for element in [icon, words, button] as [FrameworkElement] {
            element.horizontalAlignment = .center
            stack.children.append(element)
        }
        return covering(stack)
    }

    static func covering(_ content: UIElement) -> Border {
        let border = Border()
        border.background = SidebarStyle.clear
        border.child = content
        return border
    }
}

@MainActor
final class BrowserDialogCard {
    let view = Grid()
    var answer: (_ accept: Bool, _ text: String?) -> Void = { _, _ in }
    private(set) var hasKeyboard = false
    private var field: TextBox?
    private var accept: Button?
    private var shadow: CardShadow?
    private var kind = BrowserJavaScriptDialog.Kind.alert
    private var shown: BrowserJavaScriptDialog?
    private var kept: (dialog: BrowserJavaScriptDialog, words: String)?
    private var place = NewPlace()

    init() {
        view.background = SolidColorBrush(UWP.Color(a: 20, r: 0, g: 0, b: 0))
        view.visibility = .collapsed
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .escape: self.finish(self.kind == .alert)
            case .enter where self.field?.focusState ?? .unfocused != .unfocused: self.finish(true)
            default: return
            }
            args.handled = true
        }
    }

    func show(_ dialog: BrowserJavaScriptDialog?, takesKeyboard: Bool) {
        if let shown, let field { kept = (shown, field.text) }
        shown = dialog
        view.children.clear()
        shadow = nil
        field = nil
        accept = nil
        hasKeyboard = false
        view.visibility = dialog == nil ? .collapsed : .visible
        guard let dialog else { return }
        place.appear()
        kind = dialog.kind
        let card = StackPanel()
        card.spacing = 10
        card.children.append(ConversationStyle.prose(BrowserPanelText.dialogTitle(dialog), size: 14, semibold: true))
        let message = ConversationStyle.prose(BrowserPanelText.dialogMessage(dialog), size: ConversationStyle.calloutSize)
        message.maxLines = 16
        message.textTrimming = .characterEllipsis
        card.children.append(message)
        if dialog.kind == .prompt {
            let field = TextBox()
            field.text = kept.flatMap { $0.dialog == dialog ? $0.words : nil } ?? dialog.defaultPrompt
            DroppedWords.take(on: field)
            try? AutomationProperties.setName(field, BrowserPanelText.dialogTitle(dialog))
            card.children.append(field)
            self.field = field
        }
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.horizontalAlignment = .right
        if dialog.kind != .alert {
            buttons.children.append(ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.finish(false) })
        }
        let accept = ConversationStyle.prominentButton(BrowserPanelText.dialogAccept(dialog)) { [weak self] in self?.finish(true) }
        buttons.children.append(accept)
        self.accept = accept
        card.children.append(buttons)
        let (raised, shadow) = Self.raise(card)
        self.shadow = shadow
        view.children.append(raised)
        guard takesKeyboard else { return }
        try? view.updateLayout()
        focus()
        try? field?.selectAll()
    }

    func focus() {
        _ = try? (field ?? accept as WinUI.Control?)?.focus(.programmatic)
    }

    static func raise(_ card: StackPanel) -> (view: Grid, shadow: CardShadow) {
        let frame = Border()
        frame.child = card
        frame.padding = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        frame.background = WindowsTheme.elevated.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ComposerParts.corners(10)
        let shadow = CardShadow(cornerRadius: 10, fill: WindowsTheme.elevated, look: .dialog), raised = Grid()
        raised.margin = Thickness(left: 16, top: 24, right: 16, bottom: 16)
        raised.maxWidth = 420
        raised.minWidth = 260
        raised.verticalAlignment = .top
        raised.horizontalAlignment = .center
        for part in [shadow.view, frame] as [FrameworkElement] { raised.children.append(part) }
        return (raised, shadow)
    }

    private func finish(_ accept: Bool) {
        guard place.takesPress else { return }
        let words = field?.text
        field = nil
        kept = nil
        answer(accept, words)
    }
}

@MainActor
final class BrowserFindRow {
    let view = Grid()
    var search: (_ text: String, _ matchCase: Bool) -> Void = { _, _ in }
    var step: (_ backward: Bool) -> Void = { _ in }
    var close: () -> Void = {}
    private let field = TextBox()
    private let result = ConversationStyle.steady(ComposerParts.label("", size: ConversationStyle.captionSize))
    private let matchCase = Button()
    private let matchCaseWord = ComposerParts.label("Aa", size: 12, weight: 600)
    private let matchCaseFill = Border()
    private(set) var matchesCase = false
    private(set) var isComposing = false
    static let replaceGlyph = "\u{E8AB}"
    var toggleReplace: () -> Void = {}
    private var replaceButton: (button: Button, fill: Border)?
    var showsReplace = false {
        didSet {
            guard let replaceButton else { return }
            replaceButton.fill.background = showsReplace ? WindowsTheme.selectedFill.brush : nil
            try? AutomationProperties.setItemStatus(replaceButton.button, showsReplace ? L10n.string("Selected") : "")
        }
    }

    static func style(_ field: TextBox, name: String) {
        SidebarStyle.styleSearch(field, cornerRadius: 6, fill: WindowsTheme.elevated)
        for state in ["", "PointerOver", "Focused"] {
            _ = field.resources?.insert("TextControlBackground\(state)", ComposerParts.clear)
            _ = field.resources?.insert("TextControlBorderBrush\(state)", ComposerParts.clear)
        }
        field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.fontSize = ConversationStyle.calloutSize
        field.placeholderText = name
        field.verticalAlignment = .center
        try? AutomationProperties.setName(field, name)
        HeldKeys.repeats(in: field)
    }

    init(name: String = L10n.string("Find in page"), offersReplace: Bool = false) {
        view.minHeight = 36
        view.columnSpacing = 6
        view.padding = Thickness(left: 10, top: 0, right: 8, bottom: 0)
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.visibility = .collapsed
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(ComposerParts.glyph("\u{E721}", size: 12))
        Self.style(field, name: name)
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        field.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        field.textChanged.addHandler { [weak self] _, _ in
            guard let self, self.view.visibility == .visible else { return }
            self.search(self.field.text, self.matchesCase)
        }
        try? Grid.setColumn(field, 1)
        view.children.append(field)
        try? Grid.setColumn(result, 2)
        view.children.append(result)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.verticalAlignment = .center
        ComposerParts.styleFlat(matchCase, radius: 7)
        matchCase.content = matchCaseWord
        SidebarStyle.leastSquare(ComposerParts.buttonSize, of: matchCase)
        matchCase.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        try? AutomationProperties.setName(matchCase, L10n.string("Match Case"))
        try? ToolTipService.setToolTip(matchCase, L10n.string("Match Case"))
        matchCase.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.matchesCase.toggle()
            self.drawMatchCase()
            self.search(self.field.text, self.matchesCase)
        }
        if offersReplace {
            let key = WindowsFixedKey.replaceInFile.keys(in: WindowsShortcutPreferences.shared.table)
            let words = L10n.string("Replace") + (key.map { " (\($0))" } ?? "")
            let button = ComposerParts.iconButton(Self.replaceGlyph, name: words, size: 13, foreground: WindowsTheme.text,
                                                  fill: nil, radius: 7)
            button.click.addHandler { [weak self] _, _ in self?.toggleReplace() }
            let fill = Border()
            fill.child = button
            fill.cornerRadius = ComposerParts.corners(7)
            buttons.children.append(fill)
            replaceButton = (button, fill)
        }
        matchCaseFill.child = matchCase
        matchCaseFill.cornerRadius = ComposerParts.corners(7)
        buttons.children.append(matchCaseFill)
        func add(_ glyph: String, _ name: String, _ action: @escaping @MainActor () -> Void) {
            let button = ComposerParts.iconButton(glyph, name: name, size: 13, foreground: WindowsTheme.text, fill: nil,
                                                  radius: ComposerParts.buttonSize / 2)
            button.click.addHandler { _, _ in action() }
            buttons.children.append(button)
        }
        add("\u{E70E}", L10n.string("Previous")) { [weak self] in self?.step(true) }
        add("\u{E70D}", L10n.string("Next")) { [weak self] in self?.step(false) }
        add("\u{E711}", L10n.string("Close")) { [weak self] in self?.close() }
        try? Grid.setColumn(buttons, 3)
        view.children.append(buttons)
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            if args.key == .escape {
                guard !self.isComposing else { return }
                args.handled = true
                return self.close()
            }
            let goesBack = TaskKeys.command(args.key, in: .findBar) == .previousFindMatch
            guard goesBack || args.key == .enter, self.field.focusState != .unfocused else { return }
            args.handled = true
            self.step(goesBack)
        }
    }

    var text: String { field.text }

    func open(with words: String? = nil) {
        view.visibility = .visible
        if let words, field.text != words { field.text = words }
        try? view.updateLayout()
        _ = try? field.focus(.programmatic)
        try? field.selectAll()
    }

    func hide() {
        view.visibility = .collapsed
        show(nil)
    }

    func show(_ found: BrowserFindResult?) {
        result.text = found.map { $0.matches == 0 ? L10n.string("No results") : "\($0.activeMatch)/\($0.matches)" } ?? ""
        ScreenReader.say(result.text, from: field)
    }

    func tell(_ words: String) {
        result.text = words
        ScreenReader.say(words, from: field)
    }

    private func drawMatchCase() {
        matchCaseFill.background = matchesCase ? WindowsTheme.selectedFill.brush : nil
        matchCaseWord.foreground = (matchesCase ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        try? AutomationProperties.setItemStatus(matchCase, matchesCase ? L10n.string("Selected") : "")
    }
}
