import WinUI

struct ComposerWaitWords: Equatable {
    var words: String
    var mustAnswerFirst: Bool

    init?(_ wait: ApprovalWaitSend?, isRunning: Bool, isShellMode: Bool, hasMessage: Bool) {
        guard let wait, isRunning, !isShellMode, hasMessage else { return nil }
        words = wait.hint
        mustAnswerFirst = wait == .mustAnswerFirst
    }
}

@MainActor
final class ComposerWaitHint {
    let view = Grid()
    private let mark = ComposerParts.glyph(ComposerWaitHint.undo)
    private let words = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
    private var shown: ComposerWaitWords?
    private static let undo = "\u{E7A7}"
    private static let hand = "\u{E7C9}"

    init() {
        view.columnSpacing = 6
        view.margin = Thickness(left: Double(DesignComposerMetrics.hintSide), top: Double(DesignComposerMetrics.hintAbove),
                                right: Double(DesignComposerMetrics.hintSide), bottom: 0)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star])
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        view.children.append(mark)
        try? Grid.setColumn(words, 1)
        view.children.append(words)
        view.visibility = .collapsed
    }

    func show(_ next: ComposerWaitWords?) {
        guard next != shown else { return }
        shown = next
        view.visibility = next == nil ? .collapsed : .visible
        guard let next else { return }
        words.text = next.words
        mark.glyph = next.mustAnswerFirst ? Self.hand : Self.undo
    }
}
