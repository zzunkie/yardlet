import Foundation
import UWP
import WinUI

@MainActor
final class GrowingMarkdown {
    let view = StackPanel()
    let questions = WrittenQuestions()
    private let body: MarkdownStack
    private let place: MarkdownView.Place
    private var answer: LongAnswer
    private var more: (button: HyperlinkButton, words: TextBlock)?

    init(id: String, choices: ConversationDisclosureChoices, dialect: TranscriptMarkdownDialect, texts: FindableTexts,
         links: ConversationLinks) {
        answer = LongAnswer(id: id, choices: choices, dialect: dialect)
        place = MarkdownView.Place(texts: texts, links: links, questions: questions)
        body = MarkdownStack(tone: .primary, at: place)
        view.spacing = 8
        view.children.append(body.view)
        texts.openRest = { [weak self] in
            if self?.answer.isFolded == true { self?.toggle() }
        }
    }

    func show(_ markdown: String, isStreaming: Bool) {
        answer.read(markdown, isStreaming: isStreaming)
        place.message.blocks = answer.whole
        draw()
    }

    private func toggle() {
        answer.fold(!answer.isFolded)
        draw()
        guard answer.isFolded else { return }
        try? view.updateLayout()
        try? more?.button.startBringIntoView()
    }

    private func draw() {
        body.show(answer.shown)
        guard answer.canFold else {
            more?.button.visibility = .collapsed
            return
        }
        let more = more ?? makeMore()
        self.more = more
        let title = L10n.string(answer.isFolded ? "Show more" : "Show less")
        more.button.visibility = .visible
        guard more.words.text != title else { return }
        more.words.text = title
        try? AutomationProperties.setName(more.button, title)
    }

    private func makeMore() -> (button: HyperlinkButton, words: TextBlock) {
        let words = ConversationStyle.text("", size: ConversationStyle.captionSize, selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        let button = HyperlinkButton()
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.content = words
        button.click.addHandler { [weak self] _, _ in self?.toggle() }
        view.children.append(button)
        return (button, words)
    }
}

@MainActor
final class MarkdownFolds {
    var isOpen: [[Int]: Bool] = [:]
}

@MainActor
final class MarkdownMessage {
    var blocks: [TranscriptMarkdownBlock] = []
}

@MainActor
enum MarkdownView {
    static let mostColors = 1_500
    static let blockSpacing = WindowsTheme.proseBlockSpacing - ConversationStyle.proseLineSpacing

    struct Drawn {
        let element: UIElement?
        var grow: (@MainActor (TranscriptMarkdownBlock) -> Bool)?
    }

    struct Place {
        var texts: FindableTexts?
        var path: [Int] = []
        var links = ConversationLinks()
        var folds = MarkdownFolds()
        var message = MarkdownMessage()
        var questions: WrittenQuestions?
        var unfold: (@MainActor () -> Void)?
        var isShown: (@MainActor () -> Bool)?
        var marker = ""
        var listDepth = 0

        func inside(_ index: Int) -> Place {
            var place = self
            place.path.append(index)
            if index > 0 { place.marker = "" }
            return place
        }

        func item(_ index: Int, marked mark: String) -> Place {
            var place = self
            place.path.append(index)
            place.marker = String(repeating: "  ", count: listDepth) + mark + " "
            place.listDepth += 1
            return place
        }

        @MainActor
        func mark(_ block: TextBlock, _ text: String, byLine: Bool = false, links placed: [ConversationLinks.Placed] = [],
                  actions: [TextMenu.Action] = [], code: String? = nil, showRest: (@MainActor () -> Void)? = nil,
                  here: (@MainActor (Bool) -> Void)? = nil) {
            if let texts {
                let marker = code == nil || self.marker.isEmpty ? self.marker : self.marker + "\n"
                texts.add(block, at: .block(path), showing: text, byLine: byLine, links: placed, actions: actions,
                          part: .init(marker: marker, whole: code, isShown: isShown, showRest: showRest), unfold: unfold, here: here)
            } else {
                if !placed.isEmpty { TextMenu.offer(on: block, links: placed) }
                WholeWords.offerCopy(on: block)
            }
        }
    }

    static func element(_ markdown: String, dialect: TranscriptMarkdownDialect = .standard,
                        texts: FindableTexts? = nil, links: ConversationLinks = ConversationLinks()) -> StackPanel {
        let blocks = TranscriptMarkdownDocument(markdown, dialect: dialect).blocks
        let place = Place(texts: texts, links: links)
        place.message.blocks = blocks
        return stack(blocks, tone: .primary, at: place)
    }

    static func pageElement(_ entry: WorkspaceMarkdownFile.Entry, links: ConversationLinks) -> FrameworkElement? {
        switch entry {
        case let .block(.heading(level, content), _):
            let sizes: [Int: Double] = [1: 26, 2: 21, 3: 17, 4: 15]
            let words = text(content, size: sizes[level] ?? 14, links: links)
            words.fontWeight = UWP.FontWeight(weight: level == 1 ? 700 : 600)
            let levels: [Int: AutomationHeadingLevel] = [1: .level1, 2: .level2, 3: .level3]
            try? AutomationProperties.setHeadingLevel(words, levels[level] ?? .level4)
            guard level <= 2 else { return words }
            let heading = StackPanel()
            heading.spacing = level == 1 ? 10 : 8
            heading.children.append(words)
            heading.children.append(rule())
            return heading
        case let .block(block, _), let .listItems(block, _, _, _):
            return element(block, tone: .primary, at: Place(links: links)) as? FrameworkElement
        case let .table(table, _):
            return FileTable.framed(table)
        }
    }

    private static func stack(_ blocks: [TranscriptMarkdownBlock], tone: ConversationStyle.Tone,
                              at place: Place) -> StackPanel {
        let stack = MarkdownStack(tone: tone, at: place)
        stack.show(blocks)
        return stack.view
    }

    static func drawn(_ block: TranscriptMarkdownBlock, tone: ConversationStyle.Tone, at place: Place) -> Drawn {
        switch block {
        case .unorderedList, .orderedList:
            let list = MarkdownList(tone: tone, at: place)
            _ = list.show(block)
            return Drawn(element: list.view, grow: list.show)
        case let .table(headers, rows, alignments):
            let table = MarkdownTable(AnswerTable(headers: headers, rows: rows, alignments: alignments), tone: tone, at: place)
            return Drawn(element: spaced(table.card()), grow: table.show)
        case let .code(language, code):
            let card = MarkdownCode.card(language: language, code: code, at: place)
            return Drawn(element: spaced(card.view), grow: card.block.grow)
        case let .paragraph(content):
            let prose = MarkdownProse(content, size: ConversationStyle.bodySize, tone: tone, links: place.links)
            place.mark(prose.block, content.plainText, links: prose.links)
            return Drawn(element: prose.block) { next in
                guard case let .paragraph(content) = next else { return false }
                prose.show(content)
                return true
            }
        case let .heading(level, content):
            let prose = heading(level, content, tone: tone, at: place)
            return Drawn(element: prose.block) { next in
                guard case .heading(level, let content) = next else { return false }
                prose.show(content)
                return true
            }
        case let .blockQuote(blocks):
            let inner = MarkdownStack(tone: .secondary, at: place)
            inner.show(blocks)
            return Drawn(element: quote(inner.view)) { next in
                guard case let .blockQuote(blocks) = next else { return false }
                inner.show(blocks)
                return true
            }
        default:
            return Drawn(element: spaced(element(block, tone: tone, at: place)))
        }
    }

    private static func spaced(_ element: UIElement?) -> UIElement? {
        guard let box = element as? FrameworkElement else { return element }
        let margin = box.margin
        box.margin = Thickness(left: margin.left, top: margin.top, right: margin.right,
                               bottom: margin.bottom + ConversationStyle.proseLineSpacing)
        return element
    }

    private static func element(_ block: TranscriptMarkdownBlock, tone: ConversationStyle.Tone, at place: Place) -> UIElement? {
        switch block {
        case .paragraph, .heading, .blockQuote, .unorderedList, .orderedList:
            return drawn(block, tone: tone, at: place).element
        case let .code(language, code):
            return codeBlock(language: language, code: code, at: place)
        case let .mermaid(code):
            return DiagramBlock.view(code, pages: place.links.pages) { back, findIsHere in
                codeBlock(language: "mermaid", code: code, at: place, action: back, findIsHere: findIsHere)
            }
        case let .table(headers, rows, alignments):
            return MarkdownTable(AnswerTable(headers: headers, rows: rows, alignments: alignments), tone: tone, at: place).card()
        case .divider:
            let rule = Border()
            rule.height = 1
            rule.background = WindowsTheme.separator.brush
            return rule
        case let .details(summary, isOpen, blocks):
            return details(summary, isOpen: isOpen, blocks, tone: tone, at: place)
        case let .pictures(pictures):
            let message = place.message
            return AnswerPictures.view(pictures, of: { message.blocks.allPictures }, links: place.links)
        case let .visualization(visualization):
            return EmbeddedPageBlock.visualization(visualization, links: place.links)
        case let .suggestedTask(task):
            return CodexAnswerCards.suggestedTask(task, links: place.links)
        case let .questions(questions):
            return place.questions?.view(questions, at: place.path) ?? CodexAnswerCards.questions(questions)
        case let .reviewComments(comments):
            let folds = place.folds, path = place.path
            return CodexAnswerCards.reviewComments(comments, links: place.links, isOpen: folds.isOpen[path] ?? false) {
                folds.isOpen[path] = $0
            }
        }
    }

    private static func heading(_ level: Int, _ content: TranscriptInlineContent, tone: ConversationStyle.Tone,
                                at place: Place) -> MarkdownProse {
        let (size, weight): (Double, UInt16) = switch level {
        case 1: (17, 600)
        case 2: (15, 600)
        case 3: (13, 700)
        default: (13, 600)
        }
        let prose = MarkdownProse(content, size: size, tone: tone, links: place.links)
        prose.block.fontWeight = UWP.FontWeight(weight: weight)
        place.mark(prose.block, content.plainText, links: prose.links)
        if level <= 2 { prose.block.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0) }
        return prose
    }

    private static func quote(_ words: StackPanel) -> Border {
        let quote = Border()
        quote.borderThickness = Thickness(left: 3, top: 0, right: 0, bottom: 0)
        quote.borderBrush = WindowsTheme.strongSeparator.brush
        quote.padding = Thickness(left: 10, top: 0, right: 0, bottom: 0)
        quote.child = words
        return quote
    }

    private static func details(_ summary: String, isOpen: Bool, _ blocks: [TranscriptMarkdownBlock],
                                tone: ConversationStyle.Tone, at place: Place) -> UIElement {
        let heading = ConversationStyle.prose(summary, tone: tone, selectable: false)
        heading.fontWeight = UWP.FontWeight(weight: 500)
        place.mark(heading, summary)
        let state = Unfolding()
        var inner = place
        let outer = place.unfold
        inner.unfold = { [weak state] in
            outer?()
            state?.open()
        }
        let folds = place.folds, path = place.path
        let isShownAround = place.isShown
        inner.isShown = { folds.isOpen[path] ?? isOpen && isShownAround?() != false }
        let made = CodexAnswerCards.details(heading, name: summary, isOpen: folds.isOpen[path] ?? isOpen,
                                            body: stack(blocks, tone: tone, at: inner)) { folds.isOpen[path] = $0 }
        state.open = made.open
        made.card.tag = state
        return made.card
    }

    private final class Unfolding {
        var open: @MainActor () -> Void = {}
    }

    private static func text(_ content: TranscriptInlineContent, size: Double, links: ConversationLinks) -> TextBlock {
        let prose = MarkdownProse(content, size: size, tone: .primary, links: links), block = prose.block
        if !prose.links.isEmpty { TextMenu.offer(on: block, links: prose.links) }
        WholeWords.offerCopy(on: block)
        return block
    }

    static func plainText(_ attributed: AttributedString, links: ConversationLinks) -> String? {
        ProseRuns(attributed, joins: false, target: links.target).plain?.text
    }

    static func wide(_ table: AnswerTable, links: ConversationLinks) -> StackPanel {
        let table = MarkdownTable(table, tone: .primary, at: Place(links: links))
        table.fitWhenOpened()
        return table.view
    }

    static func codeBlock(language: String?, code: String) -> UIElement {
        codeBlock(language: language, code: code, at: Place())
    }

    private static func codeBlock(language: String?, code: String, at place: Place, action: UIElement? = nil,
                                  findIsHere: (@MainActor (Bool) -> Void)? = nil) -> UIElement {
        MarkdownCode.card(language: language, code: code, at: place, action: action, findIsHere: findIsHere).view
    }

    static func highlighted(_ code: String, language: String?) -> TextBlock {
        let block = codeText()
        color(block, code, codeTokens(in: code, language: language))
        return block
    }

    static func codeText() -> TextBlock {
        let block = ConversationStyle.text("", size: ConversationStyle.codeSize, wraps: false)
        block.textTrimming = .none
        block.fontFamily = ConversationStyle.codeFont()
        block.lineHeight = (ConversationStyle.codeSize * 1.25).rounded()
        return block
    }

    static func codeTokens(in code: String, language: String?) -> [TranscriptCodeSyntax.Token] {
        Array(TranscriptCodeSyntax.tokens(in: code, language: language).prefix(mostColors))
    }

    static func color(_ block: TextBlock, _ code: String, _ tokens: [TranscriptCodeSyntax.Token]) {
        var shown = CodeRuns()
        show(CodeRuns(code, tokens), in: block, after: &shown)
    }

    static func show(_ runs: CodeRuns, in block: TextBlock, after shown: inout CodeRuns) {
        let change = shown.show(runs)
        for _ in 0..<change.gone { block.inlines.removeAtEnd() }
        for piece in change.new {
            let run = Run()
            run.text = piece.text
            if let kind = piece.kind { run.foreground = ConversationStyle.codeColor(kind).brush }
            block.inlines.append(run)
        }
    }

    static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }
}
