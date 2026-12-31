import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class PasswordItemDialog {
    private static let width: Double = 472
    private static let labelWidth: Double = 130
    private static let usesWithoutScrolling = 5
    private enum Reading { case reading, ready, failed }

    private let vault: VaultCenter
    private let uses: [VaultUse]
    private var draft: VaultItemDraft
    private var start: VaultItemDraft
    private var reading: Reading
    private var isBusy = false
    private var isAsking = false
    private var deletedSites: [String] = []
    private var previous: [VaultPreviousPassword]?
    private var entries: [UUID: PasswordEntry] = [:]
    private var liveCode: PasswordLiveCode?

    private let dialog = ContentDialog()
    private lazy var leaving = DialogLeaving(dialog)
    private let fields = ContentControl()
    private let form = StackPanel()
    private let name = TextBox()
    private let passwordHolder = Border()
    private let secretRows = StackPanel()
    private let previousHolder = Border()
    private let codeHolder = Border()
    private let setupKey = TextBox()
    private let sitesProblem = ConnectorSetupParts.problem(L10n.string("Separate sites with commas, such as example.com, mail.example.com."))
    private let keyProblem = ConnectorSetupParts.problem(L10n.string("Setup key or otpauth:// address"))
    private let deleting = Border()
    private let problem = ConnectorSetupParts.problem()
    private var passwordEntry: PasswordEntry?
    private var typing: [@MainActor () -> Void] = []
    private var keepButton: Button?
    private var saysNotCopied = false
    private lazy var tellCopied: @MainActor (Bool) -> Void = { [weak self] in self?.noteCopied($0) }

    private var original: VaultItem? { draft.original }

    init(vault: VaultCenter, item: VaultItem?, sites: [String] = [], username: String = "") {
        self.vault = vault
        draft = VaultItemDraft(item, sites: sites, username: username)
        start = draft
        uses = item.map { vault.uses(of: $0.id, limit: 20) } ?? []
        reading = item == nil ? .ready : .reading
    }

    func open(over owner: FrameworkElement, closed: @escaping @MainActor (_ passkeySites: [String]) -> Void) {
        guard let root = owner.xamlRoot else { return }
        build()
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.maxHeight = max(220, Double(root.size.height) - 300)
        let body = ConnectorSetupParts.column(spacing: 18, [fields])
        body.padding = Thickness(left: 0, top: 0, right: 14, bottom: 2)
        if !uses.isEmpty { body.children.append(recentUses()) }
        scroller.content = body
        let content = ConnectorSetupParts.scrolling(scroller, above: [deleting, problem])
        content.width = ContentDialog.width(Self.width, over: root)
        _ = dialog.resources?.insert("ContentDialogMaxWidth", Self.width + 80)
        dialog.title = original?.name ?? L10n.string("New sign-in")
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Save")
        if original != nil { dialog.secondaryButtonText = L10n.string("Delete…") }
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: root)
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            if self?.leaving.discards() == true { return }
            args?.cancel = true
            guard let self else { return }
            self.typed()
            guard self.dialog.isPrimaryButtonEnabled else { return }
            self.submit { try await $0.save() }
        }
        dialog.secondaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.askToDelete()
        }
        leaving.hasTyped = { [weak self] in
            guard let self else { return false }
            self.typed()
            return self.draft.isWritten(over: self.start)
        }
        leaving.goBack = { [weak self] in self?.changed() }
        dialog.closing.addHandler { [weak self] _, args in
            guard let self else { return }
            if self.isBusy || !self.leaving.mayClose() { args?.cancel = true }
        }
        changed()
        Task {
            if reading == .reading { Task { await read() } }
            _ = try? await dialog.showAsync()?.get()
            closed(deletedSites)
        }
    }

    private func read() async {
        guard let id = original?.id else { return }
        if let secret = await vault.secret(of: id) {
            draft.read(secret)
            start = draft
            reading = .ready
        } else {
            reading = .failed
            ConnectorSetupParts.tell(HostWords.passwordUnreadable, in: problem)
        }
        drawSecretRows()
        drawPrevious()
        drawCode()
        changed()
        if reading == .ready { WindowKeyboard.give(to: name) }
    }

    private func build() {
        form.spacing = 10
        fields.horizontalContentAlignment = .stretch
        fields.horizontalAlignment = .stretch
        fields.isTabStop = false
        fields.content = form
        text(name, L10n.string("Name"), draft.name) { $0.draft.name = $1 }
        let sites = TextBox()
        sites.placeholderText = "example.com"
        text(sites, L10n.string("Sites"), draft.sitesText, note: sitesProblem) { $0.draft.sitesText = $1 }
        text(TextBox(), L10n.string("Username"), draft.username) { $0.draft.username = $1 }
        for (index, field) in draft.formFields.enumerated() {
            text(TextBox(), field.title, field.value) { $0.draft.formFields[index].value = $1 }
        }
        form.children.append(Self.line(L10n.string("Password"), passwordHolder))
        drawPassword()
        secretRows.spacing = 10
        form.children.append(secretRows)
        form.children.append(previousHolder)
        PasswordParts.guardCopies(of: setupKey, tells: tellCopied)
        text(setupKey, L10n.string("Two-factor setup key"), "", note: keyProblem) {
            $0.draft.setupKey = $1
            $0.drawCode()
        }
        form.children.append(codeHolder)
        let policy = SettingsGroup.choice(named: L10n.string("Agent use"),
                                          options: VaultItem.Policy.allCases.map { ($0.rawValue, $0.title) },
                                          selected: draft.policy.rawValue) { [weak self] value in
            guard let policy = VaultItem.Policy(rawValue: value) else { return }
            self?.draft.policy = policy
        }
        policy.horizontalAlignment = .left
        form.children.append(Self.line(L10n.string("Agent use"), policy))
        if let original, original.hasPasskey {
            form.children.append(Self.line("", PasswordParts.small(L10n.format(
                "Passkey · made %@", original.createdAt.formatted(date: .abbreviated, time: .omitted)))))
        }
        if let original { deleting.child = question(deleting: original) }
        for part in [previousHolder, codeHolder] { part.visibility = .collapsed }
        deleting.visibility = .collapsed
        drawKeyPlaceholder()
    }

    private func text(_ field: TextBox, _ title: String, _ value: String, note: TextBlock? = nil,
                      write: @escaping @MainActor (PasswordItemDialog, String) -> Void) {
        field.text = value
        try? AutomationProperties.setName(field, title)
        follow({ field.text }, write)
        field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        guard let note else { return form.children.append(Self.line(title, field)) }
        form.children.append(Self.line(title, ConnectorSetupParts.column(spacing: 3, [field, note])))
    }

    private func follow(_ read: @escaping @MainActor () -> String,
                        _ write: @escaping @MainActor (PasswordItemDialog, String) -> Void) {
        var known = read()
        typing.append { [weak self] in
            let words = read()
            guard let self, words != known else { return }
            known = words
            write(self, words)
            self.changed()
        }
    }

    private func typed() {
        for take in typing { take() }
    }

    static func line(_ title: String, _ content: FrameworkElement) -> Grid {
        let words = SettingsGroup.text(title)
        words.horizontalTextAlignment = .right
        words.maxLines = 2
        words.margin = Thickness(left: 0, top: 7, right: 0, bottom: 0)
        return line(labelledBy: words, content)
    }

    private static func line(labelledBy label: FrameworkElement, _ content: FrameworkElement) -> Grid {
        let line = Grid()
        line.columnSpacing = 12
        SidebarStyle.columns(line, [SidebarStyle.words(labelWidth, size: 12, atMost: 190), SidebarStyle.star])
        label.verticalAlignment = .top
        line.children.append(label)
        try? Grid.setColumn(content, 1)
        content.verticalAlignment = .center
        line.children.append(content)
        return line
    }

    private static func sideBySide(_ field: FrameworkElement, _ controls: [FrameworkElement]) -> Grid {
        ConnectorSetupParts.ending(field, controls)
    }

    private func changed() {
        let sites = draft.sites(suffixes: vault.suffixes)
        ConnectorSetupParts.show(sitesProblem, when: sites == nil)
        ConnectorSetupParts.show(keyProblem, when: draft.oneTimeCode == nil)
        if !leaving.isAsking { dialog.isPrimaryButtonEnabled = reading == .ready && !isBusy && draft.canSave(suffixes: vault.suffixes) }
        dialog.isSecondaryButtonEnabled = !isBusy
        let isEditable = reading == .ready && !isBusy
        if fields.isEnabled != isEditable { fields.isEnabled = isEditable }
    }

    private func drawPassword() {
        let title = L10n.string("Password")
        let entry = PasswordEntry(title, placeholder: original?.hasPassword == true ? L10n.string("Unchanged") : "",
                                  tells: tellCopied) { [weak self] in
            self?.draft.password = $0
            self?.changed()
        }
        passwordEntry = entry
        typing.append { entry.typed() }
        var controls: [FrameworkElement] = []
        if original?.hasPassword == true {
            controls.append(showButton(title, reason: L10n.string("show the saved password")) { [weak self] secret in
                self?.draft.password.isEmpty == true ? secret.password : nil
            })
        }
        controls.append(MailParts.iconButton("\u{E710}", name: L10n.string("Add Secret Field")) { [weak self] in
            guard let self else { return }
            let field = VaultItemDraft.SecretField(saved: nil)
            self.draft.secretFields.append(field)
            self.drawSecretRow(field, isNew: true)
            self.changed()
        })
        passwordHolder.child = Self.sideBySide(entry.view, controls)
    }

    private func showButton(_ title: String, field: UUID? = nil, reason: String,
                            saved: @escaping @MainActor (VaultSecret) -> String?) -> Button {
        let button = ConversationStyle.compactButton()
        func name(_ button: Button, _ words: String) {
            button.content = words
            try? AutomationProperties.setName(button, "\(title), \(words)")
        }
        name(button, L10n.string("Show a saved password"))
        button.click.addHandler { [weak self] sender, _ in
            guard let self, let id = self.original?.id, let button = sender as? Button else { return }
            guard let entry = field.map({ self.entries[$0] }) ?? self.passwordEntry else { return }
            if entry.isShown {
                entry.show(false)
                name(button, L10n.string("Show a saved password"))
                return
            }
            Task {
                guard await self.isConfirmed(reason) else { return }
                guard let secret = await self.vault.secret(of: id) else {
                    return ConnectorSetupParts.tell(HostWords.passwordUnreadable, in: self.problem)
                }
                entry.show(true, saved(secret))
                name(button, L10n.string("Hide"))
            }
        }
        return button
    }

    private func drawSecretRows() {
        secretRows.children.clear()
        entries = [:]
        for field in draft.secretFields { drawSecretRow(field) }
        ConnectorSetupParts.show(secretRows, when: !draft.secretFields.isEmpty)
    }

    private func drawSecretRow(_ field: VaultItemDraft.SecretField, isNew: Bool = false) {
        let id = field.id, title = field.saved == nil ? L10n.string("Secret field") : field.field.title
        let entry = PasswordEntry(title, placeholder: field.saved == nil ? "" : L10n.string("Unchanged"),
                                  tells: tellCopied) { [weak self] value in
            self?.change(id) { $0.field.value = value }
        }
        entries[id] = entry
        typing.append { entry.typed() }
        var controls: [FrameworkElement] = []
        if let saved = field.saved {
            controls.append(showButton(title, field: id, reason: L10n.string("show a saved secret field")) { [weak self] secret in
                guard self?.draft.secretFields.first(where: { $0.id == id })?.field.value.isEmpty == true,
                      let fields = secret.fields, fields.indices.contains(saved) else { return nil }
                return fields[saved].value
            })
        }
        let line: Grid
        controls.append(MailParts.iconButton("\u{E738}", name: "\(title), \(L10n.string("Remove"))") { [weak self] in
            guard let self, PressOnce.takes(),
                  let index = self.draft.secretFields.firstIndex(where: { $0.id == id }) else { return }
            self.draft.secretFields.remove(at: index)
            self.entries[id] = nil
            KeptKeyboard.handOn(from: self.secretRows.children.getAt(UInt32(index)),
                                to: KeptKeyboard.controls(in: self.passwordHolder).last)
            self.secretRows.children.removeAt(UInt32(index))
            ConnectorSetupParts.show(self.secretRows, when: !self.draft.secretFields.isEmpty)
            self.changed()
        })
        let row = Self.sideBySide(entry.view, controls)
        if field.saved == nil {
            let label = TextBox()
            label.placeholderText = L10n.string("Field name")
            try? AutomationProperties.setName(label, L10n.string("Field name"))
            follow({ label.text }) { dialog, words in dialog.change(id) { $0.field.label = words } }
            label.textChanged.addHandler { [weak self] _, _ in self?.typed() }
            line = Self.line(labelledBy: label, row)
            if isNew {
                label.loaded.addHandler { sender, _ in _ = try? (sender as? TextBox)?.focus(.programmatic) }
            }
        } else {
            line = Self.line(title, row)
        }
        secretRows.children.append(line)
        ConnectorSetupParts.show(secretRows, when: true)
    }

    private func change(_ id: UUID, _ edit: (inout VaultItemDraft.SecretField) -> Void) {
        guard let index = draft.secretFields.firstIndex(where: { $0.id == id }) else { return }
        edit(&draft.secretFields[index])
        changed()
    }

    private func drawPrevious() {
        ConnectorSetupParts.show(previousHolder, when: draft.previousCount > 0)
        guard draft.previousCount > 0 else { return }
        let content: FrameworkElement
        if let previous {
            let list = ConnectorSetupParts.column(spacing: 6)
            list.margin = Thickness(left: 0, top: 7, right: 0, bottom: 0)
            for password in previous {
                let field = TextBox()
                field.isReadOnly = true
                field.text = password.password
                Self.stylePlain(field)
                PasswordParts.guardCopies(of: field, tells: tellCopied)
                let when = L10n.format("Replaced %@", password.replacedAt.formatted(date: .abbreviated, time: .shortened))
                try? AutomationProperties.setName(field, when)
                list.children.append(ConnectorSetupParts.column(spacing: 1, [field, PasswordParts.small(when)]))
            }
            let hide = SettingsGroup.button(L10n.string("Hide")) { [weak self] in
                self?.previous = nil
                self?.drawPrevious()
            }
            KeptKeyboard.name(hide, "previous passwords")
            list.children.append(hide)
            content = list
        } else {
            let show = SettingsGroup.button(L10n.string("Show a saved password")) { [weak self] in self?.showPrevious() }
            KeptKeyboard.name(show, "previous passwords")
            content = ConnectorSetupParts.line([PasswordParts.small(L10n.format("%lld kept", Int64(draft.previousCount))), show])
        }
        KeptKeyboard.keep(in: previousHolder) {
            previousHolder.child = Self.line(L10n.string("Previous passwords"), content)
        }
    }

    private static func stylePlain(_ field: TextBox) {
        for (state, fill) in [("", ComposerParts.clear), ("PointerOver", ComposerParts.clear),
                              ("Disabled", ComposerParts.clear), ("Focused", WindowsTheme.selectedFill.brush)] {
            _ = field.resources?.insert("TextControlBackground" + state, fill)
            _ = field.resources?.insert("TextControlBorderBrush" + state, ComposerParts.clear)
        }
        field.background = ComposerParts.clear
        field.borderBrush = ComposerParts.clear
        field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.minHeight = 0
        field.fontFamily = ConversationStyle.codeFont()
        field.fontSize = ConversationStyle.smallCodeSize
    }

    private func isConfirmed(_ reason: String) async -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        let isConfirmed = await vault.confirmPerson(reason)
        if !isConfirmed, let words = LocalRefusals.shared.words(about: .confirming) {
            ConnectorSetupParts.tell(words, in: problem)
        }
        return isConfirmed
    }

    private func showPrevious() {
        guard let id = original?.id else { return }
        Task {
            guard await isConfirmed(L10n.string("show the previous passwords")) else { return }
            guard let secret = await vault.secret(of: id) else {
                return ConnectorSetupParts.tell(HostWords.passwordUnreadable, in: problem)
            }
            previous = secret.previousPasswords
            drawPrevious()
        }
    }

    private func drawKeyPlaceholder() {
        setupKey.placeholderText = original?.hasOneTimeCode == true && !draft.removesCode
            ? L10n.string("Unchanged") : L10n.string("Setup key or otpauth:// address")
    }

    private func drawCode() {
        let isShown = draft.savedCode != nil && draft.setupKey.isEmpty
        ConnectorSetupParts.show(codeHolder, when: isShown)
        drawKeyPlaceholder()
        guard isShown, let secret = draft.savedCode else {
            codeHolder.child = nil
            liveCode = nil
            return
        }
        let change = SettingsGroup.button(L10n.string(draft.removesCode ? "Undo" : "Remove")) { [weak self] in
            self?.draft.removesCode.toggle()
            self?.drawCode()
            self?.changed()
        }
        KeptKeyboard.name(change, "saved code")
        let row: FrameworkElement
        if draft.removesCode {
            liveCode = nil
            let words = SettingsGroup.text(L10n.string(draft.holdsMoreThanCode ? "Removed when you save"
                : "This item has only its code. Delete it instead."))
            words.verticalAlignment = .center
            row = Self.sideBySide(words, [change])
            row.horizontalAlignment = .left
        } else {
            let code = PasswordLiveCode(vault: vault, secret: secret, tells: tellCopied)
            liveCode = code
            row = ConnectorSetupParts.line(spacing: 10, [code.view, change])
        }
        KeptKeyboard.keep(in: codeHolder) { codeHolder.child = Self.line(L10n.string("Code"), row) }
    }

    private func recentUses() -> StackPanel {
        let title = L10n.string("Recent use"), list = PasswordParts.plainGroup(inset: 10)
        for use in uses {
            let isFilled = use.outcome == .filled
            let when = PasswordParts.small(use.at.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
            when.width = TextScale.shared.value.width(120, holding: 12, atMost: 190)
            ConversationStyle.steadyDigits(when)
            let place = MiddleLabel([use.taskTitle ?? "—", VaultSite.host(of: use.origin)].joined(separator: " · "),
                                    size: SettingsStyle.detailFontSize, color: WindowsTheme.text, weight: 400).view
            let outcome = PasswordParts.small(L10n.string(isFilled ? "Filled" : "Refused"))
            outcome.fontWeight = UWP.FontWeight(weight: 500)
            if !isFilled { outcome.foreground = ComposerParts.orange.brush }
            let row = Grid()
            row.columnSpacing = 10
            SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
            for (column, words) in ([when, place, outcome] as [FrameworkElement]).enumerated() {
                try? Grid.setColumn(words, Int32(column))
                row.children.append(words)
            }
            list.append(row, padding: 6)
        }
        let scroller = ScrollViewer()
        scroller.maxHeight = 160
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = uses.count > Self.usesWithoutScrolling
        scroller.useSystemFocusVisuals = true
        try? AutomationProperties.setName(scroller, title)
        scroller.content = list.view
        let box = Border()
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = ConversationStyle.corners(8)
        box.child = scroller
        return ConnectorSetupParts.column(spacing: 6, [ConnectorSetupParts.heading(title), box])
    }

    private func question(deleting item: VaultItem) -> Border {
        let words = SettingsGroup.text(L10n.format("Delete “%@”?", item.name), isTitle: true)
        words.verticalAlignment = .center
        let delete = SettingsGroup.button(L10n.string("Delete")) { [weak self] in self?.submit { try await $0.delete() } }
        let keep = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in
            guard let self else { return }
            KeptKeyboard.handOn(from: self.deleting, to: self.name)
            ConnectorSetupParts.show(self.deleting, when: false)
        }
        keepButton = keep
        return SettingsGroup([ConnectorSetupParts.ending(words, [delete, keep])]).view
    }

    private func askToDelete() {
        guard original != nil, !isBusy else { return }
        ConnectorSetupParts.show(deleting, when: true)
        try? deleting.updateLayout()
        _ = try? keepButton?.focus(.programmatic)
    }

    private func noteCopied(_ isCopied: Bool) {
        if !isCopied {
            WindowsBeep.refuse()
            ConnectorSetupParts.tell(ConversationStyle.notCopied, in: problem)
        } else {
            LocalRefusals.shared.clear(.copying)
            if saysNotCopied { ConnectorSetupParts.show(nil, in: problem) }
        }
        saysNotCopied = !isCopied
    }

    private func submit(_ work: @escaping @MainActor (PasswordItemDialog) async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        saysNotCopied = false
        ConnectorSetupParts.show(nil, in: problem)
        changed()
        Task {
            var failure: String?
            do {
                try await work(self)
            } catch {
                failure = error.localizedDescription
            }
            isBusy = false
            if let failure {
                ConnectorSetupParts.tell(failure, in: problem)
                changed()
            } else {
                leaving.finish()
            }
        }
    }

    private func save() async throws {
        try await draft.save(in: vault)
    }

    private func delete() async throws {
        guard let original else { return }
        try await vault.delete(original.id)
        if original.hasPasskey { deletedSites = original.sites }
    }
}

@MainActor
final class PasswordEntry {
    let view = Border()
    let title: String
    private(set) var isShown = false
    private let placeholder: String
    private let tells: @MainActor (Bool) -> Void
    private let onChange: @MainActor (String) -> Void
    private var words = ""
    private var read: @MainActor () -> String = { "" }

    init(_ title: String, placeholder: String, tells: @escaping @MainActor (Bool) -> Void = ConversationStyle.tellCopied,
         onChange: @escaping @MainActor (String) -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.tells = tells
        self.onChange = onChange
        show(false)
    }

    func show(_ isShown: Bool, _ saved: String? = nil) {
        self.isShown = isShown
        if isShown {
            let field = TextBox()
            field.placeholderText = placeholder
            field.text = saved ?? words
            field.fontFamily = ConversationStyle.codeFont()
            PasswordParts.guardCopies(of: field, tells: tells)
            words = field.text
            read = { field.text }
            field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
            set(field)
        } else {
            let field = PasswordBox()
            field.placeholderText = placeholder
            field.password = words
            words = field.password
            read = { field.password }
            field.passwordChanged.addHandler { [weak self] _, _ in self?.typed() }
            set(field)
        }
    }

    private func set(_ field: FrameworkElement) {
        try? AutomationProperties.setName(field, title)
        view.child = field
    }

    func typed() {
        let words = read()
        guard words != self.words else { return }
        self.words = words
        onChange(words)
    }
}
