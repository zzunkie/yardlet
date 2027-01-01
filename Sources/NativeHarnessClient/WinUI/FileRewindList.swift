import Foundation
import UWP
import WinUI

@MainActor
final class FileRewindList {
    static let conflictRows = 6
    private static let rowHeight: Double = 34

    let view = StackPanel()
    var onChange: @MainActor () -> Void = {}
    private var rests: [StackPanel] = []
    private let choose: @MainActor (String, Bool) -> Void

    init(choose: @escaping @MainActor (String, Bool) -> Void) {
        self.choose = choose
        view.padding = DesignParts.sides(2, 0, 14)
    }

    static func unreachableRows(of review: FileRewindReview) -> Int {
        review.skipped.count + (review.supportsFileSelection ? 0 : review.files.count)
    }

    static func more(_ count: Int) -> String { L10n.format("%lld more files", Int64(count)) }

    func show(_ review: FileRewindReview?) {
        view.children.clear()
        rests = []
        guard let review else { return }
        if review.files.isEmpty { view.children.append(DesignParts.quietWords(L10n.string("No files to change."))) }
        append(review.files[...], picks: review.supportsFileSelection, to: view)
        guard !review.skipped.isEmpty else { return }
        let title = ConversationStyle.prose(
            L10n.string(review.skipped.count == 1 ? "This file stays as it is:" : "These files stay as they are:"),
            size: DesignParts.captionSize, tone: .secondary)
        title.margin = DesignParts.sides(0, Double(DesignSpaceMetrics.s12), 0, Double(DesignSpaceMetrics.s4))
        view.children.append(title)
        append(review.skipped[...], to: view)
    }

    private func append(_ files: ArraySlice<FileRewindReview.File>, picks: Bool, to panel: StackPanel) {
        for file in files.prefix(FileRewindReviewing.rowsAtOnce) { panel.children.append(row(file, picks: picks)) }
        continues(with: files.dropFirst(FileRewindReviewing.rowsAtOnce), in: panel) { [weak self] rest, next in
            self?.append(rest, picks: picks, to: next)
        }
    }

    private func append(_ files: ArraySlice<RewindSkippedFile>, to panel: StackPanel) {
        for file in files.prefix(FileRewindReviewing.rowsAtOnce) { panel.children.append(row(file)) }
        continues(with: files.dropFirst(FileRewindReviewing.rowsAtOnce), in: panel) { [weak self] rest, next in
            self?.append(rest, to: next)
        }
    }

    private func continues<File>(with rest: ArraySlice<File>, in panel: StackPanel,
                                 _ append: @escaping @MainActor (ArraySlice<File>, StackPanel) -> Void) {
        guard !rest.isEmpty else { return }
        let next = StackPanel(), place = rests.count
        rests.append(next)
        let button = DesignParts.button(Self.more(rest.count), as: .quiet, size: .small) { [weak self] in
            guard let self, self.rests.indices.contains(place) else { return }
            let next = self.rests[place]
            let hadKeyboard = KeptKeyboard(in: next) != nil
            next.children.clear()
            append(rest, next)
            guard hadKeyboard, let first = KeptKeyboard.controls(in: next).first else { return }
            WindowKeyboard.give(to: first)
        }
        button.horizontalAlignment = .left
        next.children.append(button)
        panel.children.append(next)
    }

    private func row(_ file: FileRewindReview.File, picks: Bool) -> UIElement {
        let note = DesignParts.quietWords(file.note, size: DesignParts.captionSize)
        if file.unselectedReason != nil { note.foreground = WindowsTheme.warn.brush }
        let spoken = "\(file.path), \(file.note)"
        let name = Self.name(file.path, size: DesignParts.wordSize)
        let lead: FrameworkElement
        if picks {
            let box = DesignChoiceParts.checkBox(spoken, isOn: file.isSelectedByDefault)
            box.content = name
            box.horizontalAlignment = .stretch
            box.horizontalContentAlignment = .stretch
            box.verticalContentAlignment = .center
            let path = file.path
            let change: @MainActor (Bool) -> Void = { [weak self] isChosen in
                self?.choose(path, isChosen)
                self?.onChange()
            }
            box.checked.addHandler { _, _ in change(true) }
            box.unchecked.addHandler { _, _ in change(false) }
            try? AutomationProperties.setAccessibilityView(note, .raw)
            lead = box
        } else {
            lead = ConversationStyle.row([ConversationStyle.icon(ComposerParts.Glyph.file, size: 12.5), name],
                                         shortening: 1, spacing: 10)
        }
        return Self.line(lead, note, path: file.path, height: Self.rowHeight)
    }

    private func row(_ file: RewindSkippedFile) -> UIElement {
        Self.line(Self.name(file.path, size: DesignParts.captionSize),
                  DesignParts.quietWords(file.reason.words, size: DesignParts.captionSize), path: file.path, height: 22)
    }

    private static func line(_ lead: FrameworkElement, _ note: TextBlock, path: String, height: Double) -> Grid {
        let line = Grid()
        line.minHeight = height
        line.columnSpacing = Double(DesignSpaceMetrics.s8)
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        lead.verticalAlignment = .center
        try? Grid.setColumn(note, 1)
        line.children.append(lead)
        line.children.append(note)
        try? ToolTipService.setToolTip(line, path)
        return line
    }

    private static func name(_ path: String, size: Double) -> Grid {
        let parts = FileRewindReview.nameAndFolder(path)
        let name = DesignParts.words(parts.name, size: size, weight: 400)
        name.foreground = WindowsTheme.text.brush
        let row = Grid()
        row.columnSpacing = Double(DesignSpaceMetrics.s8)
        row.children.append(name)
        guard let folder = parts.folder else { return row }
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let place = DesignParts.quietWords(folder, size: size)
        try? Grid.setColumn(place, 1)
        row.children.append(place)
        return row
    }
}
