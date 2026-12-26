import Foundation
import UWP
import WinUI

@MainActor
final class TerminalHalves {
    struct Head: Equatable {
        let title: String
        let status: String?
    }

    private struct Half {
        let view: Grid
        let words: TextBlock
    }

    let view = Grid()
    var onClose: @MainActor (UUID) -> Void = { _ in }
    private var halves: [UUID: Half] = [:]
    private var heads: [UUID: Head] = [:]

    func show(_ screens: [(id: UUID, view: FrameworkElement)], isStacked: Bool) {
        for half in halves.values { half.view.children.clear() }
        halves = [:]
        view.children.clear()
        view.columnDefinitions.clear()
        view.rowDefinitions.clear()
        guard screens.count > 1 else {
            if let screen = screens.first { place(screen.view, at: 0, isStacked: isStacked) }
            return
        }
        let line = Border()
        line.background = WindowsTheme.separator.brush
        if isStacked { line.height = 1 } else { line.width = 1 }
        let sizes = [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.star]
        if isStacked { MailParts.rows(view, sizes) } else { SidebarStyle.columns(view, sizes) }
        for (index, screen) in screens.enumerated() {
            let half = half(around: screen.view, of: screen.id)
            halves[screen.id] = half
            place(half.view, at: index * 2, isStacked: isStacked)
        }
        place(line, at: 1, isStacked: isStacked)
        for (id, half) in halves { name(half, heads[id]) }
    }

    func name(_ heads: [UUID: Head]) {
        guard heads != self.heads else { return }
        self.heads = heads
        for (id, half) in halves { name(half, heads[id]) }
    }

    private func place(_ element: FrameworkElement, at index: Int, isStacked: Bool) {
        try? Grid.setRow(element, isStacked ? Int32(index) : 0)
        try? Grid.setColumn(element, isStacked ? 0 : Int32(index))
        view.children.append(element)
    }

    private func half(around screen: FrameworkElement, of id: UUID) -> Half {
        let head = Grid()
        head.minHeight = 26
        head.padding = Thickness(left: 12, top: 0, right: 4, bottom: 0)
        head.columnSpacing = 6
        head.background = TerminalColors.background.brush
        SidebarStyle.columns(head, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let glyph = ComposerParts.glyph(TaskTerminalPanel.glyph, size: 11)
        let words = ComposerParts.label("", size: 11.5, color: WindowsTheme.text, weight: 400)
        let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 9,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        close.width = 22
        close.height = 22
        close.click.addHandler { [weak self] _, _ in self?.onClose(id) }
        for (index, part) in ([glyph, words, close] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(index))
            head.children.append(part)
        }
        let view = Grid()
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star])
        view.children.append(head)
        try? Grid.setColumn(screen, 0)
        try? Grid.setRow(screen, 1)
        view.children.append(screen)
        return Half(view: view, words: words)
    }

    private func name(_ half: Half, _ head: Head?) {
        half.words.inlines.clear()
        let title = Run()
        title.text = head?.title ?? ""
        half.words.inlines.append(title)
        guard let status = head?.status else { return }
        let rest = Run()
        rest.text = "  " + status
        rest.foreground = WindowsTheme.secondaryText.brush
        half.words.inlines.append(rest)
    }
}

@MainActor
final class TerminalSplitMark {
    enum Shape {
        case whole, sideBySide, stacked
    }

    let view = Border()
    private let line = Border()

    init() {
        view.width = 15
        view.height = 12
        view.cornerRadius = ComposerParts.corners(2.5)
        view.borderBrush = WindowsTheme.secondaryText.brush
        view.borderThickness = Thickness(left: 1.2, top: 1.2, right: 1.2, bottom: 1.2)
        line.background = WindowsTheme.secondaryText.brush
        view.child = line
    }

    func show(_ shape: Shape) {
        line.visibility = shape == .whole ? .collapsed : .visible
        line.width = shape == .sideBySide ? 1.2 : .nan
        line.height = shape == .stacked ? 1.2 : .nan
    }
}
