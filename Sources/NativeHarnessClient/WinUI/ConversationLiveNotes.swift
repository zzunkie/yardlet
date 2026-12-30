import UWP
import WinUI

@MainActor
final class ConversationLiveNotes {
    private static let previewLines = 3.0

    let summary: Button
    let thought: Button
    private let summaryWords = ConversationStyle.text("", size: ConversationStyle.statusLineSize, tone: .tertiary,
                                                      selectable: false, wraps: false)
    private let thoughtWords = ConversationStyle.prose("", size: ConversationStyle.captionSize, tone: .secondary,
                                                       selectable: false)
    private let frame = Grid()
    private var live: ConversationLiveWork?

    init(open: @escaping @MainActor () -> Void) {
        summaryWords.verticalAlignment = .center
        let line = Grid()
        line.minHeight = ConversationStyle.statusLineHeight
        line.children.append(summaryWords)
        summary = ConversationStyle.plainButton(line, name: "", action: open)
        summary.horizontalAlignment = .stretch
        summary.horizontalContentAlignment = .stretch

        let lineHeight = ConversationStyle.proseLineHeight(ConversationStyle.captionSize)
        thoughtWords.lineHeight = lineHeight
        let end = StackPanel()
        end.verticalAlignment = .bottom
        end.children.append(thoughtWords)
        frame.margin = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        frame.children.append(end)
        let bar = Border()
        bar.borderBrush = WindowsTheme.separator.brush
        bar.borderThickness = Thickness(left: 2, top: 0, right: 0, bottom: 0)
        bar.child = frame
        thought = ConversationStyle.plainButton(bar, name: "", action: open)
        thought.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        thought.horizontalAlignment = .stretch
        thought.horizontalContentAlignment = .stretch
    }

    static func previewHeight(_ scale: WindowsTextScale) -> Double {
        let size = ConversationStyle.captionSize
        return previewLines * max(ConversationStyle.proseLineHeight(size), scale.size(size) * 4 / 3)
    }

    func show(_ live: ConversationLiveWork?) {
        self.live = live
    }

    func paint(isOpen: Bool) {
        frame.maxHeight = Self.previewHeight(TextScale.shared.value)
        let summary = isOpen ? nil : live?.completedSummary
        let thought = isOpen ? nil : live?.thinkingPreview.flatMap { ConversationLiveWork.thinkingExcerpt(from: $0.text) }
        put(summary, in: summaryWords, of: self.summary)
        put(thought, in: thoughtWords, of: self.thought)
    }

    private func put(_ text: String?, in words: TextBlock, of button: Button) {
        button.visibility = text == nil ? .collapsed : .visible
        guard let text, WholeWords.plain(words.text) != text else { return }
        WholeWords.show(text, in: words)
        try? AutomationProperties.setName(button, text)
    }
}
