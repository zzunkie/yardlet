import Foundation
import UWP
import WinUI

struct BrowserDownloadRows: Equatable {
    struct Row: Equatable {
        let tab: BrowserTabID
        var download: BrowserDownload

        var isRunning: Bool { download.state == .started || download.state == .inProgress }
    }

    static let limit = 3
    private(set) var rows: [Row] = []

    mutating func note(_ download: BrowserDownload, of tab: BrowserTabID, isShown: Bool) -> Bool {
        if let index = rows.firstIndex(where: { $0.tab == tab && $0.download.id == download.id }) {
            rows[index].download = download
            return true
        }
        guard isShown else { return false }
        if rows.count < Self.limit || download.state == .started {
            rows.append(Row(tab: tab, download: download))
            if rows.count > Self.limit { rows.removeFirst() }
        }
        return true
    }

    mutating func remove(_ download: Int, of tab: BrowserTabID) {
        rows.removeAll { $0.tab == tab && $0.download.id == download }
    }

    mutating func endRunning(outside open: Set<BrowserTabID>) {
        for index in rows.indices where rows[index].isRunning && !open.contains(rows[index].tab) {
            rows[index].download.state = .interrupted
        }
    }
}

@MainActor
final class BrowserDownloadList {
    let view = StackPanel()
    var cancel: @MainActor (_ download: Int, _ tab: BrowserTabID) -> Void = { _, _ in }
    var onLeave: @MainActor () -> Void = {}
    private var rows = BrowserDownloadRows()
    private var drawn: [BrowserDownloadRow] = []
    private var hasKeyboard = false

    init() {
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        view.visibility = .collapsed
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
    }

    func note(_ download: BrowserDownload, of tab: BrowserTabID, isShown: Bool) -> Bool {
        var next = rows
        defer { show(next) }
        return next.note(download, of: tab, isShown: isShown)
    }

    func endRunning(outside open: Set<BrowserTabID>) {
        var next = rows
        next.endRunning(outside: open)
        show(next)
    }

    private func dismiss(_ row: BrowserDownloadRows.Row) {
        var next = rows
        next.remove(row.download.id, of: row.tab)
        show(next)
    }

    private func show(_ next: BrowserDownloadRows) {
        guard next != rows else { return }
        rows = next
        let hadKeyboard = hasKeyboard
        let before = drawn
        drawn = next.rows.map { row in
            if let same = before.first(where: { $0.canShow(row) }) {
                same.show(row)
                return same
            }
            return BrowserDownloadRow(row, cancel: { [weak self] in self?.cancel(row.download.id, row.tab) },
                                      dismiss: { [weak self] in self?.dismiss(row) })
        }
        guard !drawn.elementsEqual(before, by: ===) else { return }
        view.children.clear()
        for row in drawn { view.children.append(row.view) }
        view.visibility = drawn.isEmpty ? .collapsed : .visible
        guard hadKeyboard else { return }
        guard let row = drawn.last else { return onLeave() }
        try? view.updateLayout()
        row.focus()
    }
}

@MainActor
private final class BrowserDownloadRow {
    let view = Grid()
    private let progress = ComposerParts.label("", size: ConversationStyle.captionSize)
    private let buttons = StackPanel()
    private var shown: BrowserDownloadRows.Row

    init(_ row: BrowserDownloadRows.Row, cancel: @escaping @MainActor () -> Void, dismiss: @escaping @MainActor () -> Void) {
        shown = row
        let download = row.download, isDone = download.state == .completed
        view.height = 40
        view.columnSpacing = 8
        view.padding = Thickness(left: 10, top: 0, right: 8, bottom: 0)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        view.children.append(ComposerParts.glyph("\u{E896}", size: 13, color: isDone ? WindowsTheme.accent : WindowsTheme.secondaryText))
        let words = StackPanel()
        words.verticalAlignment = .center
        words.children.append(ComposerParts.label(download.fileName, size: ConversationStyle.calloutSize, color: WindowsTheme.text))
        words.children.append(progress)
        try? Grid.setColumn(words, 1)
        view.children.append(words)
        buttons.orientation = .horizontal
        buttons.verticalAlignment = .center
        try? Grid.setColumn(buttons, 2)
        view.children.append(buttons)
        if row.isRunning {
            add("\u{E711}", L10n.string("Cancel"), cancel)
        } else {
            let file = URL(filePath: download.path)
            if isDone {
                add(ComposerParts.Glyph.folder, L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(file) }
            }
            add("\u{E711}", L10n.string("Close"), dismiss)
        }
        show(row)
    }

    func canShow(_ row: BrowserDownloadRows.Row) -> Bool {
        row.tab == shown.tab && row.download.id == shown.download.id && row.download.fileName == shown.download.fileName
            && (row.isRunning ? shown.isRunning : row.download.state == shown.download.state)
    }

    func show(_ row: BrowserDownloadRows.Row) {
        shown = row
        progress.text = BrowserPanelText.download(row.download)
    }

    func focus() {
        _ = try? (buttons.children.first as? Button)?.focus(.programmatic)
    }

    private func add(_ glyph: String, _ name: String, _ action: @escaping @MainActor () -> Void) {
        let button = ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        try? AutomationProperties.setHelpText(button, shown.download.fileName)
        button.click.addHandler { _, _ in action() }
        buttons.children.append(button)
    }
}
