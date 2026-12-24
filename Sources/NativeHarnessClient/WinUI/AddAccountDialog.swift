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
    private let dialog = ContentDialog()
    private let choices = WrappingRow(spacing: 4)
    private let provider = ComboBox()
    private let name = TextBox()
    private let folder = SettingsGroup.text("")
    private let linkNote = SettingsGroup.text("")
    private let problem = SettingsGroup.text("")
    private var useNew: Button?
    private var addition: AccountAddition
    private var onSignIn: @MainActor (ProviderConnection) -> Void = { _ in }
    private var onAdded: @MainActor (ProviderConnection) -> Void = { _ in }

    init(model: AppModel, harness: HarnessKind?, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        self.log = log
        self.windowHandle = windowHandle
        let harnesses = AccountAddition.harnesses(runtimeSelections: model.runtimeSelections)
        self.harnesses = harness.map { [$0] } ?? harnesses
        addition = AccountAddition(harness: harness ?? harnesses.first {
            model.runtimeSelections.selectedURL(for: $0) != nil
        } ?? harnesses.first ?? .codex)
    }

    func show(in owner: FrameworkElement, onSignIn: @escaping @MainActor (ProviderConnection) -> Void,
              onAdded: @escaping @MainActor (ProviderConnection) -> Void) {
        self.onSignIn = onSignIn
        self.onAdded = onAdded
        let content = StackPanel()
        content.spacing = 14
        content.width = Self.width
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
        problem.isTextSelectionEnabled = true
        content.children.append(problem)

        dialog.title = L10n.string("Add another account")
        dialog.content = content
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.xamlRoot = owner.xamlRoot
        dialog.requestedTheme = owner.actualTheme
        dialog.primaryButtonClick.addHandler { [weak self] _, event in
            guard let self, !self.add() else { return }
            event?.cancel = true
        }
        draw()
        log.write("account add: shown")
        Task { _ = try? await dialog.showAsync()?.get() }
    }

    private func makeAdvanced() -> Expander {
        name.header = L10n.string("Account name (optional)")
        try? AutomationProperties.setName(name, L10n.string("Account name (optional)"))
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
        folder.isTextSelectionEnabled = true
        let inner = StackPanel()
        inner.spacing = 10
        for element in [name, choose, folder, new] as [UIElement] { inner.children.append(element) }
        let advanced = Expander()
        advanced.header = L10n.string("Advanced")
        advanced.horizontalAlignment = .stretch
        advanced.horizontalContentAlignment = .stretch
        advanced.content = inner
        return advanced
    }

    private func draw(problem words: String? = nil) {
        choices.fill(harnesses.map { harness in
            AccountChip.button(harness.displayName, harness: harness, showsTitle: true,
                               isChosen: addition.isFor(harness)) { [weak self] in self?.choose(harness) }
        })
        provider.visibility = addition.takesProvider ? .visible : .collapsed
        Self.show(addition.home?.nativePath, in: folder)
        useNew?.visibility = addition.home == nil ? .collapsed : .visible
        Self.show(addition.linkNote, in: linkNote)
        Self.show(words, in: problem)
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
        guard let home = WindowsFolderPicker.chooseFolder(window: windowHandle(),
                                                          title: L10n.string("Choose existing account folder…")) else { return }
        addition.home = home
        draw()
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
            log.write("account add failed: \(error)")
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
            let names = SettingsGroup.text(section.names.joined(separator: ", "))
            names.fontFamily = ConversationStyle.codeFont()
            names.isTextSelectionEnabled = true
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
    static func section(_ homes: [DiscoveredAccountHome],
                        add: @escaping @MainActor (DiscoveredAccountHome) -> Void) -> StackPanel {
        let section = StackPanel()
        section.children.append(SettingsGroup.groupTitle(L10n.string("Accounts You Can Add")))
        let group = SettingsGroup()
        for home in homes {
            group.append(row(home) { add(home) }, padding: AccountListStyle.rowPadding,
                         separatorInset: AccountListStyle.logoSize + AccountListStyle.columnSpacing)
        }
        section.children.append(group.view)
        return section
    }

    private static func row(_ home: DiscoveredAccountHome, add: @escaping @MainActor () -> Void) -> Grid {
        let row = Grid()
        row.columnSpacing = AccountListStyle.columnSpacing
        row.background = SidebarStyle.clear
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if let logo = HarnessIcon.element(for: home.harness, size: AccountListStyle.logoSize) {
            logo.verticalAlignment = .center
            row.children.append(logo)
        }
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(AccountEntryView.title(home.email ?? home.title, organization: home.email == nil ? nil
            : AccountIdentityProjection.organizationTitle(home.organization, of: home.email), weight: 500))
        words.children.append(AccountEntryView.detail(home.subtitle))
        if home.keepsOwnHistory {
            words.children.append(AccountEntryView.note(L10n.string("Keeps its own conversation history")))
        }
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let button = ConversationStyle.grayButton(L10n.string("Add"), action: add)
        button.fontSize = SettingsStyle.detailFontSize
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, L10n.format("Add %@", home.title))
        try? Grid.setColumn(button, 2)
        row.children.append(button)
        try? ToolTipService.setToolTip(row, URL(filePath: home.path).nativePath)
        return row
    }
}

@MainActor
enum AccountChip {
    static func button(_ title: String, harness: HarnessKind?, showsTitle: Bool, isChosen: Bool,
                       action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: (isChosen ? WindowsTheme.selectedFill : WindowsTheme.subtleFill).brush)
        button.height = ComposerParts.controlHeight
        button.minWidth = ComposerParts.controlHeight
        button.borderBrush = (isChosen ? WindowsTheme.strongSeparator : WindowsTheme.subtleFill).brush
        _ = button.resources?.insert("ButtonBorderBrush", button.borderBrush as Any)
        button.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        let icon = harness.flatMap { HarnessIcon.element(for: $0) }
        let label = icon == nil || showsTitle
            ? ComposerParts.label(title, size: SettingsStyle.detailFontSize, color: WindowsTheme.text) : nil
        let inset: Double = label == nil ? 5 : 8
        button.padding = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        if let icon, let label {
            button.content = ConversationStyle.row([icon, label], spacing: 6)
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
