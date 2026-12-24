import UWP
import WinUI

@MainActor
final class CommandOutputBox {
    private var item: ConversationItem
    private var parts: Parts?
    private var showsAll = false

    private struct Parts {
        let words: TextBlock
        let scroller: ScrollViewer
        let more: HyperlinkButton
        let title: TextBlock
    }

    init(_ item: ConversationItem) { self.item = item }

    var details: String? { item.copyDetails }

    private var output: String {
        guard case let .command(command) = item.kind else { return "" }
        return command.output ?? ""
    }

    func show(_ item: ConversationItem) {
        self.item = item
        draw()
    }

    func makeView(copying command: String?) -> UIElement {
        let words = ConversationWorkLines.outputWords("")
        let scroller = ScrollViewer()
        scroller.content = words
        let title = ConversationStyle.text("", size: ConversationStyle.captionSize, selectable: false, wraps: false)
        title.foreground = WindowsTheme.accentText.brush
        let more = HyperlinkButton()
        more.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        more.content = title
        more.click.addHandler { [weak self] _, _ in
            self?.showsAll.toggle()
            self?.draw()
        }
        let stack = StackPanel()
        stack.spacing = 5
        stack.children.append(scroller)
        stack.children.append(more)
        parts = Parts(words: words, scroller: scroller, more: more, title: title)
        draw()
        var copies = [HoverCopy(title: L10n.string("Copy output")) { [weak self] in self?.output }]
        if let command {
            copies.insert(HoverCopy(title: L10n.string("Copy command"), glyph: ConversationStyle.Glyph.terminal) { command }, at: 0)
        }
        return HoverCopy.over(ConversationWorkLines.outputFrame(stack), copies)
    }

    private func draw() {
        guard let parts else { return }
        let output = output, window = CodexCommandOutputWindow(output)
        let offersMore = window.isTruncated && item.phase != .running
        let showsAll = showsAll && offersMore
        let text = showsAll ? output : window.text
        if parts.words.text != text { parts.words.text = text }
        parts.scroller.maxHeight = showsAll ? ConversationWorkLines.outputHeight : .infinity
        parts.more.visibility = offersMore ? .visible : .collapsed
        guard offersMore else { return }
        let title = showsAll ? L10n.string("Show less") : L10n.format("Show more (%lld characters)", Int64(output.count))
        parts.title.text = title
        try? AutomationProperties.setName(parts.more, title)
    }
}
