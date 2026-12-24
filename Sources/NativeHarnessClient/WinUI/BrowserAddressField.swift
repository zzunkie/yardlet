import Foundation
import Observation
import UWP
import WinSDK
import WinUI

@MainActor
final class BrowserAddressField {
    let field = TextBox()
    let list = Grid()
    var open: (_ destination: String?, _ typed: String) -> Void = { _, _ in }
    var leave: () -> Void = {}
    var onChange: () -> Void = {}
    var currentAddress: () -> String = { "" }
    private(set) var hasKeyboard = false
    private let rows = StackPanel()
    private let shadow = CardShadow(cornerRadius: 10, fill: WindowsTheme.elevated, look: .menu)
    private let autocomplete = BrowserAddressAutocomplete(
        history: { AppBrowser.shared.addressHistory }, service: AppBrowser.shared.searchSuggest)
    private var placedAddress = ""
    private var placedText: String?
    private var suggestedFor: String?
    private var isComposing = false
    private var isDeleting = false
    private var reads = 0

    init() {
        SidebarStyle.styleSearch(field, cornerRadius: 7, fill: WindowsTheme.subtleFill)
        field.placeholderText = L10n.string("Search Google or type a URL")
        BrowserPanelParts.useCodeFont(field)
        CodeFont.shared.follow(self) { [weak self] in
            if let self { BrowserPanelParts.useCodeFont(self.field) }
        }
        field.minHeight = 0
        field.height = 30
        field.padding = Thickness(left: 10, top: 5, right: 10, bottom: 4)
        field.verticalAlignment = .center
        field.isSpellCheckEnabled = false
        field.isTextPredictionEnabled = false
        try? AutomationProperties.setName(field, L10n.string("Search Google or type a URL"))
        let card = Border()
        card.child = rows
        card.padding = Thickness(left: 4, top: 4, right: 4, bottom: 4)
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ComposerParts.corners(10)
        for part in [shadow.view, card] as [FrameworkElement] { list.children.append(part) }
        list.verticalAlignment = .top
        list.visibility = .collapsed
        try? AutomationProperties.setName(card, L10n.string("Suggestions"))
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        field.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        field.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        field.gotFocus.addHandler { [weak self] _, _ in self?.focusChanged(true) }
        field.lostFocus.addHandler { [weak self] _, _ in self?.focusChanged(false) }
        field.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, self?.take(args.key.rawValue) == true else { return }
            args.handled = true
        }
        follow()
    }

    var isEmpty: Bool { field.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func focus() {
        _ = try? field.focus(.programmatic)
        try? field.selectAll()
    }

    func show(_ address: String) {
        guard !hasKeyboard || field.text == placedAddress else { return }
        place(address)
    }

    func place(_ address: String) {
        placedAddress = BrowserTabAddress.isBlank(address) ? "" : address
        guard field.text != placedAddress else { return }
        setText(placedAddress)
    }

    func submit() {
        let chosen = autocomplete.selected.flatMap { autocomplete.selection > 0 || $0.canBeDefault ? $0 : nil }
        autocomplete.close()
        open(chosen?.destination, field.text)
    }

    private func setText(_ text: String, selecting range: (start: Int, length: Int)? = nil) {
        placedText = text
        suggestedFor = nil
        if field.text != text { field.text = text }
        try? field.select(Int32(range?.start ?? text.utf16.count), Int32(range?.length ?? 0))
    }

    private func focusChanged(_ focused: Bool) {
        hasKeyboard = focused
        if focused {
            Task { [weak self] in
                guard let self, self.hasKeyboard, self.field.text == self.placedAddress else { return }
                try? self.field.selectAll()
            }
        } else {
            autocomplete.close()
        }
    }

    private func changed() {
        onChange()
        let text = field.text
        guard text != placedText else { return }
        placedText = nil
        suggestedFor = text
        guard hasKeyboard, text != placedAddress else { return autocomplete.close() }
        let isAtEnd = Int(field.selectionStart) == text.utf16.count && field.selectionLength == 0
        autocomplete.update(typed: text, allowsInline: isAtEnd && !isDeleting && !isComposing)
        if autocomplete.rows.first?.inlineCompletion.isEmpty == false { showSelected() }
    }

    private func showSelected() {
        guard let row = autocomplete.selected else { return }
        if autocomplete.selection == 0 {
            let typed = autocomplete.typed
            setText(typed + row.inlineCompletion, selecting: (typed.utf16.count, row.inlineCompletion.utf16.count))
        } else {
            setText(row.fill)
        }
    }

    private func take(_ key: Int32) -> Bool {
        let shift = TaskKeys.isShiftDown
        guard !isComposing else { return false }
        if ![VK_SHIFT, VK_CONTROL, VK_MENU].contains(key) {
            isDeleting = key == VK_BACK || key == VK_DELETE || (TaskKeys.isControlDown && key == Int32(UInt8(ascii: "X")))
        }
        switch key {
        case VK_RETURN:
            if field.text != suggestedFor { changed() }
            submit()
        case VK_ESCAPE: escape()
        case VK_DOWN: return move(by: 1)
        case VK_UP: return move(by: -1)
        case VK_TAB where !TaskKeys.isControlDown: return move(by: shift ? -1 : 1)
        case VK_DELETE where shift: return remove(at: nil)
        default: return false
        }
        return true
    }

    private func move(by offset: Int) -> Bool {
        guard autocomplete.isOpen else { return false }
        autocomplete.move(by: offset)
        showSelected()
        return true
    }

    private func escape() {
        if autocomplete.isOpen, autocomplete.selection != 0 {
            autocomplete.select(0)
            showSelected()
        } else if autocomplete.isOpen {
            autocomplete.close()
        } else if field.text != placedAddress {
            place(currentAddress())
            try? field.selectAll()
        } else {
            leave()
        }
    }

    @discardableResult
    private func remove(at index: Int?) -> Bool {
        guard autocomplete.isOpen else { return false }
        if let index { autocomplete.select(index) }
        guard autocomplete.removeSelected() else { return false }
        if autocomplete.isOpen { showSelected() } else { setText(autocomplete.typed) }
        return true
    }

    private func follow() {
        reads += 1
        let read = reads
        let (shown, selection, typed) = withObservationTracking {
            (autocomplete.rows, autocomplete.selection, autocomplete.typed)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        rows.children.clear()
        for (index, row) in shown.enumerated() {
            rows.children.append(element(row, at: index, isSelected: index == selection, typed: typed))
        }
        list.visibility = shown.isEmpty ? .collapsed : .visible
    }

    private func element(_ row: BrowserAddressSuggestion, at index: Int, isSelected: Bool, typed: String) -> UIElement {
        let line = Grid()
        line.height = 30
        line.columnSpacing = 9
        line.padding = Thickness(left: 8, top: 0, right: 4, bottom: 0)
        line.cornerRadius = ComposerParts.corners(6)
        line.background = isSelected ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let glyph = switch row.kind {
        case .page: "\u{E774}"
        case .search: row.isFromHistory ? "\u{E81C}" : "\u{E721}"
        }
        line.children.append(ComposerParts.glyph(glyph, size: 12))
        let words = Self.words(row, typed: typed)
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        if row.isFromHistory {
            let remove = ComposerParts.iconButton("\u{E711}", name: L10n.string("Remove suggestion"), size: 9,
                                                  foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            remove.width = 22
            remove.height = 22
            remove.isTabStop = false
            remove.allowFocusOnInteraction = false
            remove.opacity = isSelected ? 1 : 0
            remove.click.addHandler { [weak self] _, _ in self?.remove(at: index) }
            try? Grid.setColumn(remove, 2)
            line.children.append(remove)
            line.pointerEntered.addHandler { _, _ in remove.opacity = 1 }
            line.pointerExited.addHandler { _, _ in remove.opacity = isSelected ? 1 : 0 }
        }
        if !isSelected {
            line.pointerEntered.addHandler { sender, _ in (sender as? Grid)?.background = WindowsTheme.hoverFill.brush }
            line.pointerExited.addHandler { sender, _ in (sender as? Grid)?.background = SidebarStyle.clear }
        }
        line.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            args.handled = true
            self.autocomplete.select(index)
            self.submit()
        }
        try? AutomationProperties.setName(line, Self.name(row))
        return line
    }

    private static func name(_ row: BrowserAddressSuggestion) -> String {
        switch row.kind {
        case .page: [row.title, BrowserAddressRanking.shownAddress(row.destination)].filter { !$0.isEmpty }.joined(separator: " – ")
        case .search: row.isVerbatim ? row.fill + " – " + L10n.string("Google Search") : row.fill
        }
    }

    func leaveRoom(_ room: Double) {
        guard field.padding.right != room else { return }
        field.padding = Thickness(left: 10, top: 5, right: room, bottom: 4)
    }

    private static func words(_ row: BrowserAddressSuggestion, typed: String) -> TextBlock {
        let block = ComposerParts.label("", size: 12.5, color: WindowsTheme.text, weight: 400)
        func add(_ text: String, _ color: ThemeColor? = nil, bold: Bool = false) {
            let run = Run()
            run.text = text
            if let color { run.foreground = color.brush }
            if bold { run.fontWeight = UWP.FontWeight(weight: 600) }
            block.inlines.append(run)
        }
        switch row.kind {
        case .page:
            if !row.title.isEmpty {
                add(row.title)
                add(" – ", WindowsTheme.secondaryText)
            }
            add(BrowserAddressRanking.shownAddress(row.destination), WindowsTheme.accentText)
        case .search where row.isVerbatim:
            add(row.fill)
            add(" – " + L10n.string("Google Search"), WindowsTheme.secondaryText)
        case .search:
            let typed = typed.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, row.fill.lowercased().hasPrefix(typed.lowercased()) {
                add(String(row.fill.prefix(typed.count)))
                add(String(row.fill.dropFirst(typed.count)), bold: true)
            } else {
                add(row.fill)
            }
        }
        return block
    }
}
