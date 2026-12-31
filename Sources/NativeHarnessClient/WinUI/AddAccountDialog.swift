import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AddAccountDialog {
    private static let width: Double = 440
    private let model: AppModel
    private let windowHandle: @MainActor () -> UInt64
    private let log: QAEventLog
    private let harnesses: [HarnessKind]
    private let isGiven: Bool
    private let dialog = ContentDialog()
    private let choices = WrappingRow(spacing: 4)
    private let provider = ComboBox()
    private let name = TextBox()
    private let folder = SettingsGroup.text("", selectable: true)
    private let linkNote = SettingsGroup.text("")
    private let problem = SettingsGroup.prose()
    private let advanced = StackPanel()
    private let caret = ConversationStyle.caret(isOpen: false, size: 9)
    private var useNew: Button?
    private var addition: AccountAddition
    private var onSignIn: @MainActor (ProviderConnection) -> Void = { _ in }
    private var onAdded: @MainActor (ProviderConnection) -> Void = { _ in }

    init(model: AppModel, harness: HarnessKind?, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        self.log = log
        self.windowHandle = windowHandle
        let harnesses = AccountAddition.harnesses(runtimeSelections: model.runtimeSelections)
        let given = harness.map { [$0] }
        self.harnesses = given ?? harnesses
        isGiven = given != nil
        addition = AccountAddition(harness: harness ?? harnesses.first {
            model.runtimeSelections.selectedURL(for: $0) != nil
        } ?? harnesses.first ?? .codex)
    }

    func show(in owner: FrameworkElement, onSignIn: @escaping @MainActor (ProviderConnection) -> Void,
              onAdded: @escaping @MainActor (ProviderConnection) -> Void) {
        self.onSignIn = onSignIn
        self.onAdded = onAdded
        let content = StackPanel()
        content.spacing = 18
        content.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        try? AutomationProperties.setName(choices.view, L10n.string("Harness"))
        content.children.append(choices.view)
        provider.header = L10n.string("Model provider")
        provider.placeholderText = L10n.string("Choose provider")
        provider.horizontalAlignment = .stretch
        for item in AccountAddition.piProviders { provider.items.append(item.title) }
        provider.selectionChanged.addHandler { [weak self] _, _ in self?.chooseProvider() }
        content.children.append(provider)
        content.children.append(linkNote)
        content.children.append(makeAdvanced())
        problem.foreground = SidebarStyle.red.brush
        content.children.append(problem)

        dialog.title = L10n.string("Add another account")
        dialog.content = content
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: owner.xamlRoot)
        dialog.primaryButtonClick.addHandler { [weak self] _, event in
            guard let self, !self.add() else { return }
            event?.cancel = true
        }
        draw()
        log.write("account add: shown")
        Task { _ = try? await dialog.showAsync()?.get() }
    }

    private func makeAdvanced() -> StackPanel {
        name.header = L10n.string("Account name (optional)")
        try? AutomationProperties.setName(name, L10n.string("Account name (optional)"))
        DroppedWords.take(on: name)
        name.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.addition.name = self.name.text
        }
        let choose = SettingsGroup.button(L10n.string("Choose existing account folder…")) { [weak self] in self?.chooseFolder() }
        let new = SettingsGroup.button(L10n.string("Use a new account")) { [weak self] in
            self?.addition.home = nil
            self?.draw()
        }
        useNew = new
        advanced.spacing = 14
        advanced.padding = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        advanced.visibility = .collapsed
        for element in [name, choose, folder, new] as [UIElement] { advanced.children.append(element) }
        caret.width = 12
        let title = SettingsGroup.text(L10n.string("Advanced"))
        title.foreground = WindowsTheme.text.brush
        let line = ConversationStyle.disclosure(ConversationStyle.row([caret, title], spacing: 6),
                                                name: L10n.string("Advanced"), isOpen: false) { [weak self] isOpen in
            self?.caret.glyph = isOpen ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
            self?.advanced.visibility = isOpen ? .visible : .collapsed
        }
        line.minHeight = 24
        let whole = StackPanel()
        whole.children.append(line)
        whole.children.append(advanced)
        return whole
    }

    private func givenHarness(_ harness: HarnessKind) -> FrameworkElement {
        var parts: [UIElement] = [ComposerParts.label(harness.displayName, color: WindowsTheme.text)]
        if let logo = HarnessIcon.element(for: harness) { parts.insert(logo, at: 0) }
        return ConversationStyle.row(parts, spacing: 8)
    }

    private func draw(problem words: String? = nil) {
        let held = KeptKeyboard(in: choices.view)
        choices.fill(isGiven ? harnesses.map(givenHarness) : harnesses.map { harness in
            AccountChip.button(harness.displayName, harness: harness, showsTitle: true,
                               isChosen: addition.isFor(harness)) { [weak self] in self?.choose(harness) }
        })
        held?.restore(in: choices.view)
        provider.visibility = addition.takesProvider ? .visible : .collapsed
        Self.show(addition.home?.nativePath, in: folder)
        useNew?.visibility = addition.home == nil ? .collapsed : .visible
        ConnectorSetupParts.show(addition.linkNote, in: linkNote)
        ConnectorSetupParts.show(words, in: problem)
        dialog.primaryButtonText = L10n.string(addition.home == nil ? "Continue to sign in" : "Use this account")
        dialog.isPrimaryButtonEnabled = addition.canAdd(runtimeSelections: model.runtimeSelections)
    }

    private static func show(_ words: String?, in block: TextBlock) {
        block.text = words ?? ""
        block.visibility = words == nil ? .collapsed : .visible
    }

    private func choose(_ harness: HarnessKind) {
        guard !addition.isFor(harness) else { return }
        addition = AccountAddition(harness: harness, name: addition.name)
        provider.selectedIndex = -1
        draw()
    }

    private func chooseProvider() {
        let index = Int(provider.selectedIndex)
        addition.providerID = AccountAddition.piProviders.indices.contains(index) ? AccountAddition.piProviders[index].id : ""
        dialog.isPrimaryButtonEnabled = addition.canAdd(runtimeSelections: model.runtimeSelections)
    }

    private func chooseFolder() {
        let harness = addition.harness
        Task {
            guard let home = await WindowsFolderPicker.chooseFolder(
                window: windowHandle(), title: L10n.string("Choose existing account folder…")), addition.isFor(harness) else { return }
            addition.home = home
            draw()
        }
    }

    private func add() -> Bool {
        addition.name = name.text
        let isNew = addition.home == nil
        do {
            let connection = try addition.save(to: model.connections)
            log.write("account add: \(connection.harness.rawValue) \(isNew ? "new" : "existing")")
            isNew ? onSignIn(connection) : onAdded(connection)
            return true
        } catch {
            log.write("account add failed: \(QAEventLog.masked(error))")
            draw(problem: error.localizedDescription)
            return false
        }
    }
}

@MainActor
enum AccountShareDialog {
    static func show(_ sharing: AccountHomeSharing, defaultFolder: URL, in owner: FrameworkElement,
                     finish: @escaping @MainActor (_ links: Bool) -> Void) {
        let content = StackPanel()
        content.spacing = 14
        content.children.append(AccountDialogs.words(sharing.explanation(defaultFolder: defaultFolder)))
        let list = StackPanel()
        list.spacing = 12
        for section in sharing.sections {
            let block = StackPanel()
            block.spacing = 4
            block.children.append(SettingsGroup.text(section.title, isTitle: true))
            let names = SettingsGroup.text(section.names.joined(separator: ", "), selectable: true)
            names.fontFamily = ConversationStyle.codeFont()
            block.children.append(names)
            if let note = section.note { block.children.append(SettingsGroup.text(note)) }
            list.children.append(block)
        }
        let scroller = ScrollViewer()
        scroller.content = list
        scroller.maxHeight = 220
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        content.children.append(scroller)
        if let own = sharing.ownConversations(defaultFolder: defaultFolder) { content.children.append(SettingsGroup.text(own)) }

        let dialog = AccountDialogs.dialog(title: sharing.title, in: owner)
        dialog.content = content
        dialog.primaryButtonText = sharing.linkAction ?? ""
        dialog.secondaryButtonText = sharing.keepAction ?? ""
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = sharing.linkAction == nil ? .none : .primary
        Task {
            guard let result = try? await dialog.showAsync()?.get(), [.primary, .secondary].contains(result) else { return }
            finish(result == .primary)
        }
    }
}

@MainActor
enum FoundAccountRows {
    private static let columnSpacing: Double = 12
    static func section(_ homes: [DiscoveredAccountHome],
                        add: @escaping @MainActor (DiscoveredAccountHome) -> Void) -> StackPanel {
        let section = StackPanel()
        section.children.append(SettingsGroup.groupTitle(L10n.string("Accounts You Can Add"), isFirst: true))
        let group = SettingsGroup()
        for home in homes {
            group.append(row(home) { add(home) }, padding: 9, separatorInset: AccountListStyle.logoSize + columnSpacing)
        }
        section.children.append(group.view)
        return section
    }

    private static func row(_ home: DiscoveredAccountHome, add: @escaping @MainActor () -> Void) -> Grid {
        let row = Grid()
        row.columnSpacing = columnSpacing
        row.background = SidebarStyle.clear
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        row.children.append(HarnessIcon.tile(for: home.harness, size: AccountListStyle.logoSize))
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(AccountEntryView.title(home.email ?? home.title, organization: home.email == nil ? nil
            : AccountIdentityProjection.organizationTitle(home.organization, of: home.email), weight: 500, offersWhole: false))
        words.children.append(MiddleLabel(home.subtitle, size: AccountListStyle.detailSize, weight: 400, offersWhole: false).view)
        if home.keepsOwnHistory {
            words.children.append(AccountEntryView.note(L10n.string("Keeps its own conversation history")))
        }
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let button = ConversationStyle.grayButton(L10n.string("Add"), action: add)
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, L10n.format("Add %@", home.title))
        try? Grid.setColumn(button, 2)
        row.children.append(button)
        HoverHint.show(URL(filePath: home.path).nativePath, on: button, over: row)
        return row
    }
}

@MainActor
enum AccountChip {
    static func button(_ title: String, harness: HarnessKind?, showsTitle: Bool, isChosen: Bool,
                       action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: (isChosen ? WindowsTheme.selectedFill : WindowsTheme.subtleFill).brush)
        SidebarStyle.least(28, of: button)
        button.minWidth = 28
        button.borderBrush = (isChosen ? WindowsTheme.strongSeparator : WindowsTheme.subtleFill).brush
        _ = button.resources?.insert("ButtonBorderBrush", button.borderBrush as Any)
        button.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        let icon = harness.flatMap { HarnessIcon.element(for: $0) }
        let label = icon == nil || showsTitle
            ? ComposerParts.label(title, size: SettingsStyle.detailFontSize, color: WindowsTheme.text, weight: 400) : nil
        let inset: Double = label == nil ? 5 : 8
        button.padding = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        if let icon, let label {
            button.content = ConversationStyle.row([icon, label], spacing: 4)
        } else {
            button.content = icon ?? label
        }
        try? ToolTipService.setToolTip(button, title)
        try? AutomationProperties.setName(button, title)
        try? AutomationProperties.setItemStatus(button, isChosen ? L10n.string("Selected") : "")
        button.click.addHandler { _, _ in action() }
        return button
    }
}
