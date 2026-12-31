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

    func heir(of row: Row, at index: Int) -> Row? {
        if let same = rows.first(where: { $0.tab == row.tab && $0.download.id == row.download.id }) { return same }
        guard !rows.isEmpty else { return nil }
        let next = rows[min(index, rows.count - 1)]
        return next.isRunning ? nil : next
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

    init() {
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        view.visibility = .collapsed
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
        let before = drawn, held = before.firstIndex { $0.keyboard != .unfocused }
        let state = held.map { before[$0].keyboard } ?? .unfocused
        drawn = next.rows.map { row in
            if let same = before.first(where: { $0.canShow(row) }) {
                same.show(row)
                return same
            }
            return BrowserDownloadRow(row, cancel: { [weak self] in self?.cancel(row.download.id, row.tab) },
                                      dismiss: { [weak self] in self?.dismiss(row) })
        }
        guard !drawn.elementsEqual(before, by: ===) else { return }
        view.keepChildren(drawn.map(\.view), shown: before.map(\.view))
        view.visibility = drawn.isEmpty ? .collapsed : .visible
        guard let held, !drawn.contains(where: { $0 === before[held] }) else { return }
        guard state != .pointer, let heir = next.heir(of: before[held].shown, at: held),
              let row = drawn.first(where: { $0.canShow(heir) }) else { return onLeave() }
        try? view.updateLayout()
        row.takeKeyboard(state)
    }
}

@MainActor
private final class BrowserDownloadRow {
    let view = Grid()
    private let progress = ComposerParts.label("", size: ConversationStyle.captionSize)
    private let buttons = StackPanel()
    private(set) var shown: BrowserDownloadRows.Row

    init(_ row: BrowserDownloadRows.Row, cancel: @escaping @MainActor () -> Void, dismiss: @escaping @MainActor () -> Void) {
        shown = row
        let download = row.download, isDone = download.state == .completed
        view.minHeight = 40
        view.columnSpacing = 8
        view.padding = Thickness(left: 10, top: 0, right: 8, bottom: 0)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        view.children.append(ComposerParts.glyph("\u{E896}", size: 13, color: isDone ? WindowsTheme.text : WindowsTheme.secondaryText))
        let words = StackPanel()
        words.verticalAlignment = .center
        words.children.append(MiddleLabel(download.fileName, size: ConversationStyle.calloutSize, color: WindowsTheme.text,
                                          weight: 400).view)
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

    var keyboard: FocusState {
        KeptKeyboard.controls(in: buttons).map(\.focusState).first { $0 != .unfocused } ?? .unfocused
    }

    func takeKeyboard(_ state: FocusState) {
        guard let last = KeptKeyboard.controls(in: buttons).last else { return }
        last.leaveOutQuickPress()
        WindowKeyboard.give(state, to: last)
    }

    private func add(_ glyph: String, _ name: String, _ action: @escaping @MainActor () -> Void) {
        let button = BrowserPanelParts.tool(glyph, name)
        try? AutomationProperties.setHelpText(button, shown.download.fileName)
        button.click.addHandler { _, _ in action() }
        buttons.children.append(button)
    }
}
