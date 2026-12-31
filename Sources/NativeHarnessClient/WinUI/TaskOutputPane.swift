import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskOutputPane {
    typealias Output = (text: String, isTruncated: Bool)

    let view = Grid()

    private let slot = Border()
    private let copyButton = SidePanelParts.headerButton("\u{E8C8}", "Copy output")
    private let column = StackPanel()
    private var output = OutputBlocks()
    private var words: [(id: Int, block: TextBlock)] = []
    private let scroller = ScrollViewer()
    private let note = SidePanelParts.notice(L10n.string("(Earlier output not shown)"))
    private var work: Task<Void, Never>?
    private var shown: Output?
    private var isPaused = false
    private var isOver = false
    private let isRunning: @MainActor () -> Bool
    private let read: @MainActor () async -> Output?

    init(isRunning: @escaping @MainActor () -> Bool, read: @escaping @MainActor () async -> Output?) {
        self.isRunning = isRunning
        self.read = read
        view.children.append(slot)
        note.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        let stack = RailCards.stack([note, column], spacing: 0)
        stack.margin = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        scroller.content = stack
        scroller.verticalScrollBarVisibility = .auto
        copyButton.visibility = .collapsed
        copyButton.click.addHandler { [weak self] _, _ in self?.shown.map { ConversationStyle.copy($0.text) } }
        slot.child = SidePanelParts.loading(L10n.string("Loading…"))
        CodeFont.shared.follow(self) { [weak self] in
            guard let self else { return }
            for (_, block) in self.words { CodeFont.shared.apply(to: block, size: 12) }
        }
        follow()
    }

    var headerActions: [FrameworkElement] { [copyButton] }

    func close() {
        work?.cancel()
        work = nil
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused { close() } else if !isOver { follow() }
    }

    private func follow() {
        work = Task { [weak self, isRunning, read] in
            while !Task.isCancelled {
                let next = await read()
                guard !Task.isCancelled, let self else { return }
                self.show(next)
                guard isRunning() else {
                    self.isOver = true
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func show(_ next: Output?) {
        let next = next.map { (text: TerminalEscapes.stripped($0.text), isTruncated: $0.isTruncated) }
        guard let next, !next.text.isEmpty else {
            shown = nil
            copyButton.visibility = .collapsed
            slot.child = SidePanelParts.emptyState(title: L10n.string(next == nil ? "Output unavailable" : "No output yet"),
                                                   detail: nil, glyph: "\u{E756}")
            return
        }
        guard next.text != shown?.text || next.isTruncated != shown?.isTruncated else { return }
        let followsEnd = shown == nil || scroller.verticalOffset >= scroller.scrollableHeight - 24
        shown = next
        copyButton.visibility = .visible
        note.visibility = next.isTruncated ? .visible : .collapsed
        let line = followsEnd ? nil : lineInView
        draw(next)
        slot.child = scroller
        guard followsEnd || line != nil else { return }
        try? view.updateLayout()
        let place = line.map(place(of:)) ?? scroller.scrollableHeight
        guard followsEnd || abs(place - scroller.verticalOffset) > 0.5 else { return }
        _ = try? scroller.changeView(nil, place, nil, true)
    }

    private func draw(_ next: Output) {
        output.show(next.text, isCut: next.isTruncated)
        let before = words, known = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0.block) })
        words = output.blocks.map { part in
            let block = known[part.id] ?? makeBlock()
            if block.text != part.text { block.text = part.text }
            return (part.id, block)
        }
        column.keepChildren(words.map(\.block), shown: before.map(\.block))
    }

    private func makeBlock() -> TextBlock {
        let block = ConversationStyle.text("", size: ConversationStyle.smallCodeSize)
        block.fontFamily = ConversationStyle.codeFont()
        TextMenu.offer(on: block) { [weak self] in
            guard let self, self.words.count > 1, let text = self.shown?.text else { return [] }
            return [.init(title: L10n.string("Copy output")) { _ in ConversationStyle.copy(text) }]
        }
        WholeWords.offerCopy(on: block, changes: true)
        return block
    }

    private struct LineInView {
        let id: Int
        let lastID: Int
        let top: Double
        let height: Double
        let offset: Double
    }

    private var lineInView: LineInView? {
        let offset = scroller.verticalOffset
        for (id, block) in words {
            guard let top = top(of: block), top + block.actualHeight > offset else { continue }
            return LineInView(id: id, lastID: words.last?.id ?? id, top: top, height: block.actualHeight, offset: offset)
        }
        return nil
    }

    private func place(of line: LineInView) -> Double {
        guard let index = output.blocks.firstIndex(where: { (line.id...line.lastID).contains($0.id) }),
              let top = top(of: words[index].block) else { return line.offset }
        guard words[index].id == line.id else { return top }
        guard output.blocks[index].lostStart else { return line.offset + top - line.top }
        return max(top, line.offset + top - line.top + words[index].block.actualHeight - line.height)
    }

    private func top(of block: TextBlock) -> Double? {
        guard let content = scroller.content as? FrameworkElement else { return nil }
        return (try? block.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }
}
