import Foundation

@MainActor
struct LongAnswer {
    let id: String
    let choices: ConversationDisclosureChoices
    let dialect: TranscriptMarkdownDialect
    private(set) var whole: [TranscriptMarkdownBlock] = []
    private(set) var isFolded = false
    private var firstPart: [TranscriptMarkdownBlock]?

    init(id: String, choices: ConversationDisclosureChoices, dialect: TranscriptMarkdownDialect) {
        self.id = id
        self.choices = choices
        self.dialect = dialect
    }

    var canFold: Bool { firstPart != nil }
    var shown: [TranscriptMarkdownBlock] { isFolded ? firstPart ?? whole : whole }

    mutating func read(_ text: String, isStreaming: Bool) {
        whole = TranscriptMarkdownDocument(text, dialect: dialect, readings: .shared).blocks
        firstPart = isStreaming ? nil : Self.firstPart(of: text, whole: whole, dialect: dialect)
        if isStreaming, choices.choice(id) == nil, Self.window(text).hasMore { choices.record(id, isOpen: true) }
        isFolded = canFold && choices.choice(id) != true
    }

    mutating func fold(_ folds: Bool) {
        isFolded = canFold && folds
        choices.record(id, isOpen: !folds)
    }

    private static func firstPart(of text: String, whole: [TranscriptMarkdownBlock],
                                  dialect: TranscriptMarkdownDialect) -> [TranscriptMarkdownBlock]? {
        let window = window(text)
        guard window.hasMore else { return nil }
        let cut = TranscriptMarkdownDocument(String(window.first), dialect: dialect, readings: .shared).blocks
        let first = blocks(cut, of: whole, isFirst: true)
        return first.isEmpty || first == whole ? nil : first + [.paragraph("…")]
    }

    nonisolated static func readAhead(_ text: String, dialect: TranscriptMarkdownDialect) {
        _ = TranscriptMarkdownDocument(text, dialect: dialect, readings: .shared)
        let window = window(text)
        if window.hasMore { _ = TranscriptMarkdownDocument(String(window.first), dialect: dialect, readings: .shared) }
    }

    private nonisolated static func window(_ text: String) -> TranscriptRenderWindow {
        TranscriptRenderWindow(text: text, characterLimit: TranscriptRenderWindow.messageCharacterLimit)
    }

    private static func blocks(_ cut: [TranscriptMarkdownBlock], of whole: [TranscriptMarkdownBlock],
                               isFirst: Bool) -> [TranscriptMarkdownBlock] {
        guard let last = cut.last else { return [] }
        guard cut.count <= whole.count else { return whole }
        let index = cut.count - 1
        let end = block(last, of: whole[index], isFirst: isFirst && index == 0)
        return whole.prefix(index) + (end.map { [$0] } ?? [])
    }

    private static func block(_ cut: TranscriptMarkdownBlock, of whole: TranscriptMarkdownBlock,
                              isFirst: Bool) -> TranscriptMarkdownBlock? {
        switch (cut, whole) {
        case (_, .code), (_, .mermaid), (.heading, .heading), (.details, .details), (.pictures, .pictures),
             (.reviewComments, .reviewComments):
            return whole
        case let (.paragraph(some), .paragraph(all)):
            return all.starts(with: some) ? cut : whole
        case let (.blockQuote(some), .blockQuote(all)):
            let blocks = blocks(some, of: all, isFirst: isFirst)
            return blocks.isEmpty ? nil : .blockQuote(blocks)
        case let (.unorderedList(some, _), .unorderedList(all, isLoose)):
            let items = items(some, of: all, isFirst: isFirst)
            return items.isEmpty ? nil : .unorderedList(items, isLoose: isLoose)
        case let (.orderedList(_, some, _), .orderedList(start, all, isLoose)):
            let items = items(some, of: all, isFirst: isFirst)
            return items.isEmpty ? nil : .orderedList(start: start, items: items, isLoose: isLoose)
        default:
            return isFirst || cut == whole ? whole : nil
        }
    }

    private static func items(_ cut: [TranscriptMarkdownListItem], of whole: [TranscriptMarkdownListItem],
                              isFirst: Bool) -> [TranscriptMarkdownListItem] {
        guard let last = cut.last, cut.count <= whole.count else { return whole }
        let index = cut.count - 1, item = whole[index]
        let blocks = blocks(last.blocks, of: item.blocks, isFirst: isFirst && index == 0)
        return whole.prefix(index) + (blocks.isEmpty ? [] : [.init(blocks: blocks, checked: item.checked)])
    }
}

private extension TranscriptInlineContent {
    func starts(with other: Self) -> Bool {
        let (all, some) = (attributed, other.attributed)
        guard let end = all.characters.index(all.startIndex, offsetBy: some.characters.count, limitedBy: all.endIndex)
        else { return false }
        return AttributedString(all[..<end]) == some
    }
}
