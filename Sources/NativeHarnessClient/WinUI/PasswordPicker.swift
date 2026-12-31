import Foundation
import UWP
import WinSDK
import WinUI

@MainActor
final class PasswordPicker {
    private static let width: Double = 352
    private static let edge = Thickness(left: -6, top: -5, right: -6, bottom: -7)
    private static let listHeight: Double = 320

    private struct Row {
        let item: VaultItem
        let frame: Border
    }

    private weak var panel: BrowserPanelVault?
    private let flyout = Flyout()
    private let search = TextBox()
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private var rows: [Row] = []
    private var selected: Foundation.UUID?
    private var isComposing = false
    private var orderPlace = NewPlace()

    init(panel: BrowserPanelVault) {
        self.panel = panel
        let searchRow = SearchRow.style(search, words: L10n.string("Search passwords"), fill: WindowsTheme.subtleFill)
        search.isSpellCheckEnabled = false
        search.isTextPredictionEnabled = false
        search.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        search.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        search.textChanged.addHandler { [weak self] _, _ in self?.searched() }
        search.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, self?.take(args.key.rawValue) == true else { return }
            args.handled = true
        }
        list.spacing = 2
        scroller.content = list
        scroller.maxHeight = Self.listHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        let content = ConnectorSetupParts.column(spacing: 8, [searchRow, scroller])
        content.width = Self.width
        content.margin = Self.edge
        flyout.placement = .bottomEdgeAlignedRight
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.opened.addHandler { [weak self] _, _ in _ = try? self?.search.focus(.programmatic) }
        flyout.closed.addHandler { [weak self] _, _ in self?.panel?.isVaultPickerShown = false }
    }

    func open(over button: Button) {
        guard !flyout.isOpen, let panel else { return }
        search.text = panel.vaultPickerQuery
        selected = nil
        draw()
        try? flyout.showAt(button)
    }

    func close() {
        guard flyout.isOpen else { return }
        try? flyout.hide()
    }

    func vaultChanged() {
        guard flyout.isOpen else { return }
        let before = rows.map(\.item.id)
        draw()
        if rows.map(\.item.id) != before { orderPlace.appear() }
    }

    private func searched() {
        guard let panel, panel.vaultPickerQuery != search.text else { return }
        panel.vaultPickerQuery = search.text
        selected = nil
        draw()
    }

    private func take(_ key: Int32) -> Bool {
        guard !isComposing else { return false }
        switch key {
        case VK_DOWN: move(by: 1)
        case VK_UP: move(by: -1)
        case VK_RETURN:
            guard orderPlace.takesPress, let row = rows.first(where: { $0.item.id == selected }) else { return true }
            choose(row.item)
        case VK_ESCAPE:
            if search.text.isEmpty { close() } else { search.text = "" }
        default: return false
        }
        return true
    }

    private func move(by offset: Int) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.item.id == selected } ?? (offset > 0 ? -1 : rows.count)
        let next = rows[min(max(index + offset, 0), rows.count - 1)]
        select(next.item.id)
        try? next.frame.startBringIntoView()
        ScreenReader.say(next.item.name, from: search)
    }

    private func select(_ id: Foundation.UUID?) {
        selected = id
        for row in rows {
            row.frame.background = row.item.id == id ? WindowsTheme.selectedFill.brush : ComposerParts.clear
        }
    }

    private func choose(_ item: VaultItem) {
        guard let panel else { return }
        close()
        panel.fillFromPicker(item)
        panel.focusPage()
    }

    private func draw() {
        guard let panel else { return }
        let address = panel.tab?.currentURL, origin = address.flatMap(VaultSite.origin(of:))
        let kind = panel.vaultPickerKind, query = panel.vaultPickerQuery
        let found = panel.vault.pickerItems(for: origin, matching: query, kind: kind,
                                            first: panel.vaultItemFromEarlierStep(on: address))
        let held = search.focusState == .unfocused ? KeptKeyboard(in: list) : nil
        let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        list.children.clear()
        rows = []
        if let origin, !isSearching || !found.here.isEmpty {
            add(header: VaultPickerWords.siteTitle(VaultSite.host(of: origin), kind))
            if found.here.isEmpty { add(note: VaultPickerWords.nothingHere(kind)) }
            found.here.forEach { add($0, isHere: true, kind) }
        }
        if !found.elsewhere.isEmpty {
            add(header: VaultPickerWords.others(kind))
            found.elsewhere.forEach { add($0, isHere: false, kind) }
        }
        if isSearching, found.here.isEmpty, found.elsewhere.isEmpty { add(note: VaultPickerWords.nothingFound(kind)) }
        select(rows.contains { $0.item.id == selected } ? selected : rows.first?.item.id)
        held?.restore(in: list, or: search)
        panel.log.write("browser password picker: \(found.here.count) here, \(found.elsewhere.count) elsewhere")
    }

    private func add(header words: String) {
        let label = MiddleLabel(words, size: 11.5, weight: 600).view
        label.margin = Thickness(left: 8, top: 4, right: 8, bottom: 0)
        list.children.append(label)
    }

    private func add(note words: String) {
        let note = ConversationStyle.prose(words, size: ConversationStyle.calloutSize, tone: .secondary, selectable: false)
        note.margin = Thickness(left: 8, top: 4, right: 8, bottom: 4)
        list.children.append(note)
    }

    private func add(_ item: VaultItem, isHere: Bool, _ kind: VaultPickerKind?) {
        let fills = item.kindTitle(for: kind), detail = VaultPickerWords.detail(of: item, isHere: isHere)
        let isCode = kind == .code || !item.hasPassword && !item.hasPasskey
        let title = Grid()
        title.columnSpacing = 8
        SidebarStyle.columns(title, [SidebarStyle.star, SidebarStyle.auto])
        title.children.append(MiddleLabel(item.accountTitle, color: WindowsTheme.text, weight: 400).view)
        let what = ComposerParts.label(fills, size: 11.5, weight: 400)
        try? Grid.setColumn(what, 1)
        title.children.append(what)
        let words = ConnectorSetupParts.column(spacing: 1, [title])
        if !detail.isEmpty { words.children.append(MiddleLabel(detail, size: 11.5, weight: 400).view) }
        let sign = isCode ? PasswordParts.code : item.hasPassword ? PasswordParts.key : PasswordParts.passkey
        let line = PasswordParts.line(sign, words, [], isSmall: true)
        let name = [item.accountTitle, fills, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        let button = SidePanelParts.row(line, name: name, isSelected: false) { [weak self] in
            if self?.orderPlace.takesPress == true { self?.choose(item) }
        }
        KeptKeyboard.name(button, "fill " + item.id.uuidString)
        let holder = Grid()
        SidebarStyle.columns(holder, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        holder.children.append(button)
        if isHere, item.hasPasskeyBesidePassword, kind != .code {
            let name = L10n.format("Sign in with the passkey of %@", item.accountTitle)
            let passkey = MailParts.iconButton(PasswordParts.passkey, name: name) { [weak self] in
                guard self?.orderPlace.takesPress == true, let panel = self?.panel else { return }
                self?.close()
                panel.usePasskeyForPerson(item)
                panel.focusPage()
            }
            KeptKeyboard.name(passkey, "passkey " + item.id.uuidString)
            passkey.verticalAlignment = .center
            try? Grid.setColumn(passkey, 1)
            holder.children.append(passkey)
        }
        if item.hasPassword, kind != .code {
            let name = L10n.format("Copy password for %@", item.accountTitle)
            let copy = MailParts.iconButton(ConversationStyle.Glyph.copy, name: name) { [weak self] in
                guard self?.orderPlace.takesPress == true else { return }
                self?.close()
                self?.panel?.copyPasswordForPerson(item)
            }
            KeptKeyboard.name(copy, "copy " + item.id.uuidString)
            copy.verticalAlignment = .center
            try? Grid.setColumn(copy, 2)
            holder.children.append(copy)
        }
        let frame = Border()
        frame.cornerRadius = ComposerParts.corners(6)
        frame.child = holder
        frame.pointerEntered.addHandler { [weak self] _, _ in self?.select(item.id) }
        frame.gotFocus.addHandler { [weak self] _, _ in self?.select(item.id) }
        rows.append(Row(item: item, frame: frame))
        list.children.append(frame)
    }
}
