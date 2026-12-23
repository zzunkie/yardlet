import Foundation
import UWP
import WinUI

@MainActor
final class TaskOutputPane {
    typealias Output = (text: String, isTruncated: Bool)

    let view = Grid()

    private let slot = Border()
    private let copyButton: Button
    private let words: TextBlock
    private let scroller = ScrollViewer()
    private let note = SidePanelParts.notice(L10n.string("(Earlier output not shown)"))
    private var work: Task<Void, Never>?
    private var shown: Output?

    init(title: String, isRunning: @escaping @MainActor () -> Bool, read: @escaping @MainActor () async -> Output?,
         onClose: @escaping @MainActor () -> Void) {
        copyButton = ComposerParts.iconButton("\u{E8C8}", name: L10n.string("Copy output"), size: 12,
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        words = ConversationStyle.text("", size: ConversationStyle.smallCodeSize)
        words.fontFamily = ConversationStyle.codeFont()
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(SidePanelParts.toolbar(title: title, trailing: [copyButton], onClose: onClose))
        try? Grid.setRow(slot, 1)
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
        work = Task { [weak self] in
            while !Task.isCancelled {
                let next = await read()
                guard !Task.isCancelled, let self else { return }
                self.show(next)
                guard isRunning() else { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func close() {
        work?.cancel()
        work = nil
    }

    private func show(_ next: Output?) {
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
