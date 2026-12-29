import Foundation
import UWP
import WinUI

@MainActor
final class MarkdownProse {
    private final class Target {
        var url: URL
        init(_ url: URL) { self.url = url }
    }

    let block: TextBlock
    var links: [ConversationLinks.Placed] { placed.map(\.place) }
    private let doors: ConversationLinks
    private var content: TranscriptInlineContent
    private var runs = ProseRuns()
    private var joins = WholeWords.isOn
    private var placed: [(place: ConversationLinks.Placed, target: Target)] = []
    private var isHeld = false

    init(_ content: TranscriptInlineContent, size: Double, tone: ConversationStyle.Tone, links: ConversationLinks) {
        self.content = content
        doors = links
        block = ConversationStyle.text("", size: size, tone: tone)
        block.lineHeight = ConversationStyle.proseLineHeight(size)
        block.textAlignment = .detectFromContent
        apply(read())
    }

    func show(_ content: TranscriptInlineContent) {
        self.content = content
        refresh(asks: true)
    }

    private func refresh(asks: Bool) {
        guard !isHeld else { return }
        guard !ConversationTextSelection.isPressed(on: block) else { return wait() }
        let next = read(asks: asks)
        guard let shown = block.tag as? ShownText else {
            apply(next)
            if !placed.isEmpty { TextMenu.replaceLinks(of: block, with: links) }
            return
        }
        guard let texts = shown.texts else { return apply(next) }
        texts.change(shown, on: block, to: next.text) {
            apply(next)
            return links
        }
    }

    private func wait() {
        isHeld = true
        Task {
            while ConversationTextSelection.isPressed(on: block) { try? await Task.sleep(for: .milliseconds(16)) }
            try? await Task.sleep(for: .milliseconds(64))
            isHeld = false
            refresh(asks: true)
        }
    }

    private func read(asks: Bool = true) -> ProseRuns {
        var words = doors.words(content)
        if let (names, folder) = doors.waitingFiles(in: words) {
            let files = RememberedFileLinks.shared, known = files.known(names, in: folder)
            if !known.isEmpty { words = doors.words(content, found: known) }
            if asks {
                Task {
                    if await files.ask(names, in: folder) { refresh(asks: false) }
                }
            }
        }
        let isSame = joins == WholeWords.isOn
        joins = WholeWords.isOn
        return ProseRuns(words, joins: joins, after: isSame ? runs : ProseRuns(), target: doors.target)
    }

    private func apply(_ next: ProseRuns) {
        guard next != runs else { return }
        let chosen = chosen(), before = chosen == nil ? "" : runs.text
        if chosen == nil, let plain = next.plain {
            runs = next
            placed = []
            block.text = plain.shown
        } else {
            draw(next)
        }
        WholeWords.name(block, as: next.text, isJoined: next.isJoined)
        guard let chosen else { return }
        let range = ConversationTextSpan.moved(chosen, from: before, to: next.text)
        if range.length > 0 { TextPositions(block)?.select(range, in: block) }
    }

    private func chosen() -> NSRange? {
        guard !runs.pieces.isEmpty, !block.selectedText.isEmpty, let positions = TextPositions(block),
              let start = positions.index(of: block.selectionStart),
              let end = positions.index(of: block.selectionEnd), end > start
        else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func draw(_ next: ProseRuns) {
        guard let inlines = block.inlines else { return }
        if Int(inlines.size) < runs.pieces.count {
            inlines.clear()
            placed = []
            runs = ProseRuns()
        }
        let old = runs.pieces, change = runs.show(next)
        var index = Int(inlines.size) - old.count + change.kept
        var link = old[..<change.kept].count { $0.link != nil }
        if let changed = change.changed {
            replace(inlines.getAt(UInt32(index)), to: changed, link: link)
            index += 1
            if changed.link != nil { link += 1 }
        }
        let start = change.kept + (change.changed == nil ? 0 : 1)
        for piece in old[start..<(start + change.gone)] {
            if piece.link != nil { placed.remove(at: link) }
            inlines.removeAt(UInt32(index))
        }
        for piece in change.new {
            let words = run(piece)
            if let url = piece.link {
                let made = self.link(words, to: url, text: piece.text)
                placed.insert(made, at: link)
                inlines.insertAt(UInt32(index), made.place.place)
                link += 1
            } else {
                inlines.insertAt(UInt32(index), words)
            }
            index += 1
        }
    }

    private func replace(_ inline: Inline?, to piece: ProseRuns.Piece, link index: Int) {
        guard let url = piece.link else {
            (inline as? Run)?.text = piece.shown
            return
        }
        guard let link = inline as? Hyperlink, placed.indices.contains(index) else { return }
        (link.inlines.getAt(0) as? Run)?.text = piece.shown
        placed[index].target.url = url
        placed[index].place = .init(place: link, url: url, text: piece.text, links: doors)
        describe(link, piece, to: url)
    }

    private func run(_ piece: ProseRuns.Piece) -> Run {
        let words = Run()
        words.text = piece.shown
        guard let intent = piece.intent else { return words }
        if intent.contains(.stronglyEmphasized) { words.fontWeight = UWP.FontWeight(weight: 700) }
        if intent.contains(.emphasized) { words.fontStyle = .italic }
        if intent.contains(.code) { words.fontFamily = ConversationStyle.codeFont() }
        if intent.contains(.strikethrough) { words.textDecorations = .strikethrough }
        return words
    }

    private func link(_ words: Run, to url: URL, text: String)
        -> (place: ConversationLinks.Placed, target: Target) {
        let link = Hyperlink(), target = Target(url), doors = doors
        link.foreground = WindowsTheme.accentText.brush
        link.inlines.append(words)
        link.click.addHandler { _, _ in doors.open(target.url) }
        describe(link, .init(text: text, shown: words.text, intent: nil, link: url), to: url)
        return (.init(place: link, url: url, text: text, links: doors), target)
    }

    private func describe(_ link: Hyperlink, _ piece: ProseRuns.Piece, to url: URL) {
        let isJoined = piece.shown.utf8.count != piece.text.utf8.count
        if isJoined || (try? AutomationProperties.getName(link))?.isEmpty == false {
            try? AutomationProperties.setName(link, isJoined ? piece.text : "")
        }
        try? ToolTipService.setToolTip(link, doors.help(url))
    }
}
