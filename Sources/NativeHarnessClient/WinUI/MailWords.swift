import UWP
import WinUI

@MainActor
final class MailWords {
    let view = StackPanel()
    private let text: String
    private let color: ThemeColor?
    private let size: Double
    private let lineHeight: Double?
    private let pieces = StackPanel()
    private let more = HyperlinkButton()
    private let title = ConversationStyle.text("", size: ConversationStyle.captionSize, selectable: false, wraps: false)
    private var cuts: OutputCuts
    private var showsAll = false
    private var growing: Task<Void, Never>?

    init(_ text: String, color: ThemeColor? = nil, size: Double = 13.5, lineHeight: Double? = nil) {
        self.text = text
        self.color = color
        self.size = size
        self.lineHeight = lineHeight
        cuts = OutputCuts(text)
        view.children.append(pieces)
        let first = cuts.next()
        guard !cuts.isEmpty else {
            pieces.children.append(block(first))
            return
        }
        pieces.children.append(offeringWhole(block(first)))
        title.foreground = (color ?? WindowsTheme.accentText).brush
        more.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        more.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        more.content = title
        more.click.addHandler { [weak self] _, _ in self?.toggle() }
        view.children.append(more)
        nameMore()
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled, args.key == .c || args.key == .insert, ComposerKeys.isControlDown,
                  !ComposerKeys.isAltDown, let block = args.originalSource as? TextBlock,
                  Self.isWhole(block.selectedText, of: block.text) else { return }
            args.handled = true
            ConversationStyle.copy(self.text)
        }
    }

    func close() {
        growing?.cancel()
        growing = nil
    }

    nonisolated static func isWhole(_ selected: String, of shown: String) -> Bool {
        func words(_ text: String) -> String { text.filter { !$0.isNewline } }
        return !selected.isEmpty && words(selected) == words(shown)
    }

    private func toggle() {
        close()
        showsAll.toggle()
        nameMore()
        guard !showsAll else { return grow() }
        while pieces.children.size > 1 { pieces.children.removeAtEnd() }
        cuts = OutputCuts(text)
        _ = cuts.next()
        try? view.updateLayout()
        try? more.startBringIntoView()
    }

    private func grow() {
        guard !cuts.isEmpty else { return }
        pieces.children.append(offeringWhole(block(cuts.next())))
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.grow()
        }
    }

    private func nameMore() {
        let words = showsAll ? L10n.string("Show less") : L10n.format("Show more (%lld characters)", Int64(text.count))
        title.text = words
        try? AutomationProperties.setName(more, words)
    }

    private func block(_ words: String) -> TextBlock {
        let block = ConversationStyle.prose(words, size: size)
        if let color { block.foreground = color.brush }
        if let lineHeight { block.lineHeight = lineHeight }
        return block
    }

    private func offeringWhole(_ block: TextBlock) -> TextBlock {
        let text = text
        TextMenu.offer(on: block) {
            [TextMenu.Action(title: L10n.string("Copy message")) { _ in ConversationStyle.copy(text) }]
        }
        return block
    }
}
