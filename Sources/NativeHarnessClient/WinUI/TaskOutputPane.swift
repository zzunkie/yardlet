import Foundation
import UWP
import WinUI

@MainActor
final class TaskOutputPane {
    typealias Output = (text: String, isTruncated: Bool)

    let view = Grid()

    private let slot = Border()
    private let copyButton = SidePanelParts.headerButton("\u{E8C8}", "Copy output")
    private let words: TextBlock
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
        words = ConversationStyle.text("", size: ConversationStyle.smallCodeSize)
        words.fontFamily = ConversationStyle.codeFont()
        WholeWords.offerCopy(on: words, changes: true)
        view.children.append(slot)
        note.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        let stack = RailCards.stack([note, words], spacing: 0)
        stack.margin = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        scroller.content = stack
        scroller.verticalScrollBarVisibility = .auto
        copyButton.visibility = .collapsed
        copyButton.click.addHandler { [weak self] _, _ in self?.shown.map { ConversationStyle.copy($0.text) } }
        slot.child = SidePanelParts.loading(L10n.string("Loading…"))
        CodeFont.shared.follow(self) { [weak self] in
            guard let self else { return }
            CodeFont.shared.apply(to: self.words, size: 12)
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
        words.text = next.text
        slot.child = scroller
        guard followsEnd else { return }
        try? view.updateLayout()
        _ = try? scroller.changeView(nil, scroller.scrollableHeight, nil, true)
    }
}
