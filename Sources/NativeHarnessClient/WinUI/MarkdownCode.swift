import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MarkdownCode {
    private let language: String?
    private let place: MarkdownView.Place
    private let findIsHere: (@MainActor (Bool) -> Void)?
    private let words: TextBlock
    private let actions = StackPanel()
    private let runPlace: UInt32
    private let rest = StackPanel()
    private var code = ""
    private var runs = CodeRuns()
    private var shown: (text: String, isTruncated: Bool)?
    private var isWhole = false
    private var runButton: Button?
    private var run: (@MainActor () -> Void)?

    private init(language: String?, at place: MarkdownView.Place, hasAction: Bool,
                 findIsHere: (@MainActor (Bool) -> Void)?) {
        self.language = language
        self.place = place
        self.findIsHere = findIsHere
        runPlace = hasAction ? 1 : 0
        words = MarkdownView.codeText()
        words.textWrapping = .wrap
    }

    static func card(language: String?, code: String, at place: MarkdownView.Place, action: UIElement? = nil,
                     findIsHere: (@MainActor (Bool) -> Void)? = nil) -> (view: Border, block: MarkdownCode) {
        let block = MarkdownCode(language: language, at: place, hasAction: action != nil, findIsHere: findIsHere)
        let view = block.frame(action)
        view.tag = block
        block.show(code)
        return (view, block)
    }

    func grow(_ block: TranscriptMarkdownBlock) -> Bool {
        guard case let .code(language, code) = block, language == self.language else { return false }
        show(code)
        return true
    }

    private func show(_ code: String) {
        self.code = code
        showRunButton()
        draw()
    }

    private func draw() {
        let window = isWhole ? nil : TranscriptCodeWindow(code)
        let text = window?.text ?? code, isTruncated = window?.isTruncated ?? false
        guard shown?.text != text || shown?.isTruncated != isTruncated else { return }
        shown = (text, isTruncated)
        MarkdownView.show(CodeRuns(text, MarkdownView.codeTokens(in: text, language: language)), in: words, after: &runs)
        rest.visibility = isTruncated ? .visible : .collapsed
        let copy = TextMenu.Action(title: L10n.string("Copy code")) { [weak self] _ in
            if let self { _ = ConversationStyle.copy(self.code) }
        }
        let showRest: @MainActor () -> Void = { [weak self] in self?.showWhole() }
        place.mark(words, text, byLine: true, actions: [copy], code: text, showRest: isTruncated ? showRest : nil,
                   here: findIsHere)
    }

    private func showWhole() {
        guard !isWhole else { return }
        isWhole = true
        draw()
    }

    private func openWhole(over root: XamlRoot?) {
        guard let root else { return }
        let code = code
        let lines = WindowsPseudoConsole.isScreenReaderOn ? nil : linesView(of: code)
        let element = lines?.element ?? wholeText(of: code)
        element.width = max(320, Double(root.size.width) - 160)
        element.height = max(200, Double(root.size.height) - 260)
        let dialog = ContentDialog()
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        dialog.title = language ?? L10n.string("Code")
        dialog.content = element
        dialog.primaryButtonText = L10n.string("Copy code")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .close
        dialog.place(over: root)
        dialog.primaryButtonClick.addHandler { dialog, args in
            args?.cancel = true
            DialogCopy.tell(ConversationStyle.copy(code, tells: false), on: dialog, titled: L10n.string("Copy code"))
        }
        Task {
            _ = try? await dialog.showAsync()?.get()
            withExtendedLifetime(lines) {}
        }
    }

    private func linesView(of code: String) -> FileLinesView {
        let document = WorkspaceFileDocument(path: L10n.string("Code"), text: code, highlight: .later(keeping: UUID()))
            .highlighted(TranscriptCodeSyntax.tokens(in: code, language: language))
        return FileLinesView(document, rows: FileRows(document), bookmark: nil, showsNumbers: false) { _ in }
    }

    private func wholeText(of code: String) -> ScrollViewer {
        let words = MarkdownView.codeText()
        words.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        MarkdownView.color(words, code, MarkdownView.codeTokens(in: code, language: language))
        TextMenu.offer(on: words) { [.init(title: L10n.string("Copy code")) { _ in _ = ConversationStyle.copy(code) }] }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = words
        try? AutomationProperties.setName(scroller, L10n.string("Code"))
        return scroller
    }

    private func showRunButton() {
        run = place.links.run(AgentCommandInTerminal(language: language, code: code))
        if runButton == nil, run != nil {
            let button = ConversationStyle.runInTerminalButton { [weak self] in self?.run?() }
            actions.children.insertAt(runPlace, button)
            runButton = button
        }
        runButton?.visibility = run == nil ? .collapsed : .visible
    }

    private func frame(_ action: UIElement?) -> Border {
        let holder = Border()
        holder.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        holder.child = words
        let more = HyperlinkButton()
        more.content = L10n.string("View full code")
        more.fontSize = ConversationStyle.captionSize
        more.margin = Thickness(left: 6, top: 2, right: 6, bottom: 6)
        more.click.addHandler { [weak self] sender, _ in self?.openWhole(over: (sender as? UIElement)?.xamlRoot) }
        let look = ConversationStyle.look, line = MarkdownView.rule()
        if look.isDesign { line.margin = Thickness(left: look.codeRuleInset, top: 0, right: look.codeRuleInset, bottom: 0) }
        rest.children.append(line)
        rest.children.append(more)
        rest.visibility = .collapsed

        let stack = StackPanel()
        stack.children.append(header(action))
        if !look.isDesign { stack.children.append(MarkdownView.rule()) }
        stack.children.append(holder)
        stack.children.append(rest)
        let frame = Border()
        ConversationStyle.dressSurface(frame, fill: look.isDesign ? WindowsTheme.userBubbleFill : WindowsTheme.subtleFill,
                                       edge: ConversationStyle.surfaceEdge, radius: look.codeRadius)
        frame.child = stack
        try? AutomationProperties.setName(frame, language ?? L10n.string("Code"))
        return frame
    }

    private func header(_ action: UIElement?) -> Grid {
        let title = ConversationStyle.text(language ?? L10n.string("Code"), size: ConversationStyle.codeTitleSize,
                                           tone: .secondary, selectable: false, wraps: false)
        let look = ConversationStyle.look
        if !look.isDesign { title.fontFamily = ConversationStyle.codeFont() }
        title.verticalAlignment = .center
        let header = Grid()
        if !look.isDesign { header.background = WindowsTheme.subtleFill.brush }
        header.padding = Thickness(left: look.codeTitleLeading, top: 6, right: 8, bottom: 6)
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            header.columnDefinitions.append(column)
        }
        header.children.append(title)
        actions.orientation = .horizontal
        actions.spacing = 6
        if let action { actions.children.append(action) }
        actions.children.append(ConversationStyle.copyButton(L10n.string("Copy code")) { [weak self] in self?.code })
        try? Grid.setColumn(actions, 1)
        header.children.append(actions)
        return header
    }
}
