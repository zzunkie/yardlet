import Foundation
import UWP
import WinUI

@MainActor
final class MailFolderList {
    enum Row: Equatable {
        case folder(title: String, glyph: String, role: MailFolderRole?, depth: Int, count: Int, place: MailboxSelection,
                    detail: String?, isChosen: Bool)
        case fold(title: String, isFolded: Bool, depth: Int)
        case failure(String, asksSignIn: Bool)
        case gap
    }

    typealias Entry = KeyedRows<Row>.Entry

    var view: StackPanel { rows.view }
    private let center: MailboxCenter
    private let window: MailWindowState
    private let openConnectors: (@MainActor () -> Void)?
    private lazy var rows = KeyedRows<Row>(spacing: 1) { [unowned self] in self.make($0) }

    init(center: MailboxCenter, window: MailWindowState, openConnectors: (@MainActor () -> Void)?) {
        self.center = center
        self.window = window
        self.openConnectors = openConnectors
        try? AutomationProperties.setName(view, L10n.string("Mailboxes"))
    }

    static func entries(in center: MailboxCenter, window: MailWindowState) -> [Entry] {
        let all = Entry(id: "all", row: .folder(
            title: L10n.string("All inboxes"), glyph: MailParts.glyph(of: nil, all: true), role: nil, depth: 0,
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
        case let .failure(account, message): return .failure(message, asksSignIn: account.needsSignIn == true)
        case .gap: return .gap
        case let .folder(folder, account, depth):
            let place = MailboxSelection.folder(accountID: account.id, folderID: folder.id)
            return .folder(title: folder.name, glyph: MailParts.glyph(of: folder.role, all: false, provider: account.provider),
                           role: folder.role, depth: depth, count: folder.unreadCount ?? 0, place: place,
                           detail: account.address, isChosen: window.mailbox == place)
        }
    }

    func show(_ entries: [Entry]) {
        rows.show(entries)
    }

    private func make(_ entry: Entry) -> FrameworkElement {
        switch entry.row {
        case let .folder(title, glyph, role, depth, count, place, detail, isChosen):
            let button = Self.button(leading: 8 + Double(MailFolderIndent.steps(depth)) * 14, height: SidebarStyle.rowHeight, isSelected: isChosen)
            if isChosen { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
            let row = Grid()
            row.columnSpacing = 7
            SidebarStyle.columns(row, [SidebarStyle.sign(18, size: 13), SidebarStyle.star, SidebarStyle.auto])
            let mark = SidebarStyle.glyph(glyph, size: 13,
                                          color: role?.isSetAside == true ? SidebarStyle.red : WindowsTheme.secondaryText)
            mark.horizontalAlignment = .center
            let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
            let number = ConversationStyle.steady(SidebarStyle.label(count > 0 ? "\(count)" : "", size: 11.5))
            for (column, element) in ([mark, words, number] as [FrameworkElement]).enumerated() {
                try? Grid.setColumn(element, Int32(column))
                row.children.append(element)
            }
            button.content = row
            let value = [detail, MailText.count(count, in: role)].compactMap { $0 }
            try? AutomationProperties.setName(button, ([title] + value).joined(separator: ", "))
            button.click.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.window.show(place, in: self.center)
            }
            return button
        case let .fold(title, isFolded, depth):
            let button = Self.button(leading: 6 + Double(MailFolderIndent.steps(depth)) * 14, height: SidebarStyle.headerHeight)
            let row = Grid()
            row.columnSpacing = 5
            SidebarStyle.columns(row, [SidebarStyle.sign(12, size: 8), SidebarStyle.star])
            row.children.append(SidebarStyle.glyph(isFolded ? "\u{E76C}" : "\u{E70D}", size: 8, color: WindowsTheme.secondaryText))
            let words = MiddleLabel(title, size: SidebarStyle.labelFontSize, weight: 600, offersWhole: false).view
            try? Grid.setColumn(words, 1)
            row.children.append(words)
            button.content = row
            try? AutomationProperties.setName(button, title + ", " + L10n.string(isFolded ? "Collapsed" : "Expanded"))
            if depth == 0 { try? ToolTipService.setToolTip(button, title) }
            let id = entry.id
            button.click.addHandler { [weak self] _, _ in self?.toggle(id) }
            return button
        case let .failure(message, asksSignIn):
            let words = SidebarStyle.label(message, size: 11)
            WholeWords.wrap(words)
            if asksSignIn, let openConnectors {
                words.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
                let button = Self.button(leading: 30, height: 0)
                button.content = words
                try? AutomationProperties.setName(button, message)
                try? AutomationProperties.setHelpText(button, L10n.string("Opens Settings › Connectors"))
                button.click.addHandler { _, _ in openConnectors() }
                return button
            }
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
        SidebarStyle.least(height, of: button)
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
