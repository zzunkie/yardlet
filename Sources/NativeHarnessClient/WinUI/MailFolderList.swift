import Foundation
import UWP
import WinUI

@MainActor
final class MailFolderList {
    enum Row: Equatable {
        case folder(title: String, glyph: String, isSetAside: Bool, depth: Int, count: Int, place: MailboxSelection,
                    detail: String?, isChosen: Bool)
        case fold(title: String, isFolded: Bool, depth: Int)
        case failure(String)
        case gap
    }

    struct Entry: Equatable {
        var id: String
        var row: Row
    }

    let view = StackPanel()
    private let center: MailboxCenter
    private let window: MailWindowState
    private var drawn: [(entry: Entry, element: FrameworkElement)] = []

    init(center: MailboxCenter, window: MailWindowState) {
        self.center = center
        self.window = window
        view.spacing = 1
        try? AutomationProperties.setName(view, L10n.string("Mailboxes"))
    }

    static func entries(in center: MailboxCenter, window: MailWindowState) -> [Entry] {
        let all = Entry(id: "all", row: .folder(
            title: L10n.string("All inboxes"), glyph: MailParts.glyph(of: nil, all: true), isSetAside: false, depth: 0,
            count: center.unreadInInboxes, place: .allInboxes, detail: nil, isChosen: window.mailbox == .allInboxes))
        return [all, Entry(id: "all/gap", row: .gap)] + MailFolderLine.lines(in: center, window: window).map { line in
            Entry(id: line.id, row: row(line, window: window))
        }
    }

    private static func row(_ line: MailFolderLine, window: MailWindowState) -> Row {
        switch line {
        case let .account(account, folded): return .fold(title: account.address, isFolded: folded, depth: 0)
        case let .labels(account, folded):
            return .fold(title: MailListText.labels(of: account.provider), isFolded: folded, depth: 1)
        case let .failure(_, message): return .failure(message)
        case .gap: return .gap
        case let .folder(folder, account, depth):
            let place = MailboxSelection.folder(accountID: account.id, folderID: folder.id)
            return .folder(title: folder.name, glyph: MailParts.glyph(of: folder.role, all: false, provider: account.provider),
                           isSetAside: folder.role.isSetAside, depth: depth, count: folder.unreadCount ?? 0, place: place,
                           detail: account.address, isChosen: window.mailbox == place)
        }
    }

    func show(_ entries: [Entry]) {
        guard entries != drawn.map(\.entry) else { return }
        let kept = Dictionary(drawn.map { ($0.entry.id, $0) }, uniquingKeysWith: { first, _ in first })
        var focused: String?
        for old in drawn where (old.element as? Control)?.focusState ?? .unfocused != .unfocused { focused = old.entry.id }
        let next = entries.map { entry in
            if let old = kept[entry.id], old.entry == entry { return old }
            return (entry: entry, element: make(entry))
        }
        view.keepChildren(next.map(\.element), shown: drawn.map(\.element))
        drawn = next
        guard let focused, let new = next.first(where: { $0.entry.id == focused }), kept[focused]?.element !== new.element
        else { return }
        try? view.updateLayout()
        _ = try? new.element.focus(.programmatic)
    }

    private func make(_ entry: Entry) -> FrameworkElement {
        switch entry.row {
        case let .folder(title, glyph, isSetAside, depth, count, place, detail, isChosen):
            let button = Self.button(leading: 2 + Double(depth) * 14, height: SidebarStyle.rowHeight, isSelected: isChosen)
            if isChosen { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
            let row = Grid()
            SidebarStyle.columns(row, [SidebarStyle.pixels(26), SidebarStyle.star, SidebarStyle.auto])
            let mark = SidebarStyle.glyph(glyph, size: 13, color: isSetAside ? SidebarStyle.red : WindowsTheme.secondaryText)
            mark.horizontalAlignment = .center
            let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
            let number = SidebarStyle.label(count > 0 ? "\(count)" : "", size: 11.5)
            for (column, element) in ([mark, words, number] as [FrameworkElement]).enumerated() {
                try? Grid.setColumn(element, Int32(column))
                row.children.append(element)
            }
            button.content = row
            let value = [detail, count > 0 ? L10n.format("%lld unread", count) : nil].compactMap { $0 }
            try? AutomationProperties.setName(button, ([title] + value).joined(separator: ", "))
            button.click.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.window.show(place, in: self.center)
            }
            return button
        case let .fold(title, isFolded, depth):
            let button = Self.button(leading: 6 + Double(depth) * 14, height: SidebarStyle.headerHeight)
            let row = Grid()
            row.columnSpacing = 5
            SidebarStyle.columns(row, [SidebarStyle.pixels(12), SidebarStyle.star])
            row.children.append(SidebarStyle.glyph(isFolded ? "\u{E76C}" : "\u{E70D}", size: 8, color: WindowsTheme.secondaryText))
            let words = SidebarStyle.label(title, semibold: true)
            try? Grid.setColumn(words, 1)
            row.children.append(words)
            button.content = row
            try? AutomationProperties.setName(button, title + ", " + L10n.string(isFolded ? "Collapsed" : "Expanded"))
            let id = entry.id
            button.click.addHandler { [weak self] _, _ in self?.toggle(id) }
            return button
        case let .failure(message):
            let words = SidebarStyle.label(message, size: 11)
            words.textWrapping = .wrap
            words.maxLines = 0
            words.margin = Thickness(left: 30, top: 4, right: 8, bottom: 4)
            return words
        case .gap:
            let gap = Border()
            gap.height = 6
            return gap
        }
    }

    private static func button(leading: Double, height: Double, isSelected: Bool = false) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button, isSelected: isSelected)
        button.height = height
        button.padding = Thickness(left: leading, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        return button
    }

    private func toggle(_ id: String) {
        for line in MailFolderLine.lines(in: center, window: window) where line.id == id {
            switch line {
            case let .account(account, _): window.toggledAccounts.formSymmetricDifference([account.id])
            case let .labels(account, _): window.foldedLabels.formSymmetricDifference([account.id])
            default: break
            }
        }
    }
}
