import Foundation
import UWP
import WinUI

@MainActor
final class GoogleClientEntry {
    let view = ConnectorSetupParts.column(spacing: 8)
    var onChange: @MainActor () -> Void = {}
    let id = ConnectorField(L10n.string("OAuth client ID")) { ConnectorSetupAssistant.validateGoogleClientID($0) }
    private let secret = ConnectorField(L10n.string("Client secret"), isSecret: true) {
        ConnectorSetupAssistant.validateGoogleSecret($0)
    }

    init(clientID: String = "") {
        id.text = clientID
        view.children.append(id.view)
        view.children.append(secret.view)
        id.onChange = { [weak self] in self?.onChange() }
        secret.onChange = { [weak self] in self?.onChange() }
    }

    var draft: GoogleClientDraft { GoogleClientDraft(id: id.text, secret: secret.text) }

    func clear(_ sent: GoogleClientDraft) {
        id.clear(sent.id)
        secret.clear(sent.secret)
    }

    func confirm(with button: Button, _ action: @escaping @MainActor () -> Void) {
        ConnectorSetupParts.confirm([id, secret], with: button, action)
    }

    private static func personalModeButton() -> Button {
        let title = L10n.string("Create a Personal Mode client")
        let button = ConnectorSetupParts.button(title, glyph: ConnectorSetupParts.outside) {
            WindowsBrowser.openLink(GoogleOAuth.personalModeURL)
        }
        button.horizontalAlignment = .left
        try? ToolTipService.setToolTip(button, GoogleOAuth.personalModeURL.absoluteString)
        return button
    }

    static func personalMode() -> StackPanel {
        ConnectorSetupParts.column(spacing: 3, [
            personalModeButton(),
            SettingsGroup.text(L10n.string("Open Google Cloud with the account you want to connect, name the client Yardlet, then paste its client ID and secret."))
        ])
    }
}

@MainActor
final class ConnectorAccountList {
    let view = ConnectorSetupParts.column(spacing: 0)
    private let center: ConnectorCenter
    private let provider: ConnectorAccountProvider
    private let card = StackPanel()
    private var rows: [Row] = []

    init(center: ConnectorCenter, provider: ConnectorAccountProvider) {
        self.center = center
        self.provider = provider
        let border = Border()
        border.background = WindowsTheme.subtleFill.brush
        border.cornerRadius = ConversationStyle.corners(8)
        border.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        border.child = card
        view.children.append(border)
    }

    func refresh() {
        let accounts = center.accounts(provider).map { ServiceAccountRow($0, in: center) }
        if rows.map(\.id) != accounts.map(\.id) {
            let kept = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            card.children.clear()
            rows = accounts.map { account in kept[account.id] ?? Row(id: account.id, center: center) }
            for (index, row) in rows.enumerated() {
                row.view.borderThickness = Thickness(left: 0, top: index == 0 ? 0 : 1, right: 0, bottom: 0)
                card.children.append(row.view)
            }
        }
        let missing = Set(center.googleAccountsMissingFromMailbox.map(\.id))
        for (row, account) in zip(rows, accounts) {
            row.show(account, mail: missing.contains(account.id) ? .missing : center.isShownInMailbox(account.account) ? .shown : .none)
        }
        ConnectorSetupParts.show(view, when: !accounts.isEmpty)
    }

    func leave() {
        for row in rows { row.leavePage() }
    }

    private enum Mail { case none, shown, missing }

    @MainActor
    private final class Row {
        let id: UUID
        let view = Border()
        private let center: ConnectorCenter
        private let content = ConnectorSetupParts.column(spacing: 6)
        private let extra = StackPanel()
        private let chips = WrappingRow(spacing: 6)
        private var moreButton: Button?
        private var drawn: ServiceAccountRow?
        private var mail = Mail.none
        private var entry: GoogleClientEntry?
        private var appPassword: ConnectorField?
        private var work: ConnectorWork?
        private var calendarWork: ConnectorWork?
        private var signInPlace = NewPlace()
        private var chipPlaces: [LocalConnectorService: NewPlace] = [:]

        init(id: UUID, center: ConnectorCenter) {
            self.id = id
            self.center = center
            view.borderBrush = WindowsTheme.separator.brush
            view.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
            ConnectorSetupParts.show(extra, when: false)
            view.child = ConnectorSetupParts.column(spacing: 8, [content, extra])
        }

        func show(_ row: ServiceAccountRow, mail: Mail) {
            guard row != drawn || mail != self.mail else { return }
            drawn = row
            self.mail = mail
            let held = KeptKeyboard(in: content)
            content.children.clear()
            let title = MiddleLabel(row.title, color: WindowsTheme.text).view
            content.children.append(ConnectorSetupParts.ending(title, controls(row)))
            if row.account.services.contains(where: \.hasGoogleUISignIn) {
                content.children.append(ConnectorSetupParts.line(spacing: 5, [
                    ComposerParts.glyph(CalendarParts.Glyph.calendar, size: 11),
                    SettingsGroup.text(L10n.string("Yardlet Calendar connected"))
                ]))
            }
            if mail == .shown {
                content.children.append(ConnectorSetupParts.line(spacing: 5, [
                    ComposerParts.glyph(MailParts.Glyph.mail, size: 11), SettingsGroup.text(L10n.string("Shown in Mail"))
                ]))
            }
            chips.fill(row.chips.map { chip($0) })
            content.children.append(chips.view)
            for reason in row.reasons { content.children.append(ConnectorSetupParts.problem(reason)) }
            for note in row.notes { content.children.append(ConnectorSetupParts.short(note)) }
            try? AutomationProperties.setName(view, row.name)
            held?.restore(in: content, or: moreButton)
        }

        private func controls(_ row: ServiceAccountRow) -> [FrameworkElement] {
            var controls: [FrameworkElement] = []
            if let busyWord = row.busyWord {
                controls = [ConnectorSetupParts.ring(12), SettingsGroup.text(busyWord),
                            SettingsGroup.button(L10n.string("Cancel")) { [weak self] in
                                guard let self, self.signInPlace.takesPress, let first = self.drawn?.enabled.first else { return }
                                self.signInPlace.appear()
                                self.center.cancelConnect(first.id)
                            }]
            } else if let action = row.action {
                let button = SettingsGroup.button(action.title) { [weak self] in self?.act() }
                button.isEnabled = row.account.provider == .google || row.canSignIn
                controls = [button]
            } else if mail == .missing {
                let button = SettingsGroup.button(L10n.string("Show in Mail")) { [weak self] in self?.showInMail() }
                try? ToolTipService.setToolTip(
                    button, L10n.string("Gmail's agent tools are connected, but Mail signs in separately."))
                controls = [button]
            }
            if let button = controls.last as? Button { KeptKeyboard.name(button, "sign in") }
            let more = more(row)
            moreButton = more
            return controls + [more]
        }

        private func act() {
            guard let row = drawn else { return }
            if row.needsClient {
                editClient()
            } else if signInPlace.takesPress, let first = row.enabled.first {
                signInPlace.appear()
                if row.account.address == nil { center.connect(first.id) } else { center.reconnect(first.id) }
            }
        }

        private func more(_ row: ServiceAccountRow) -> Button {
            let button = ConnectorSetupParts.more(L10n.format("More for %@", row.name))
            let menu = MenuFlyout()
            @discardableResult
            func add(_ title: String, action: @escaping @MainActor () -> Void) -> MenuFlyoutItem {
                let item = MenuFlyoutItem()
                item.text = title
                item.click.addHandler { _, _ in action() }
                menu.items.append(item)
                return item
            }
            if row.canReconnect, let first = row.enabled.first {
                add(L10n.string("Reconnect")) { [weak self] in self?.center.reconnect(first.id) }
            }
            if mail == .missing {
                add(L10n.string("Show in Mail with an app password…")) { [weak self] in self?.showInMail() }
            }
            if row.account.provider == .google {
                add(L10n.string("Change OAuth client for this account…")) { [weak self] in self?.editClient() }
                if center.googleBuiltInApp != nil {
                    let calendar = add(L10n.string("Sign in to Google for Yardlet Calendar")) { [weak self] in
                        self?.signInToCalendar()
                    }
                    menu.opening.addHandler { [weak self] _, _ in
                        calendar.isEnabled = self?.calendarWork?.isBusy != true
                    }
                }
            }
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            add(row.account.provider.removalWord) { [weak self] in self?.askRemoval() }
            button.flyout = menu
            return button
        }

        private func chip(_ chip: ServiceAccountRow.Chip) -> Button {
            let button = Button()
            ComposerParts.styleFlat(button, rest: chip.isOn ? WindowsTheme.subtleFill.brush : nil,
                                    border: WindowsTheme.separator.brush)
            let mark = ComposerParts.glyph(chip.isOn ? "\u{EC61}" : "\u{EA3A}", size: 12,
                                           color: chip.isOn ? chip.state.map { ConnectorSettings.color($0) } ?? WindowsTheme.accent
                                               : WindowsTheme.tertiaryText)
            let name = SettingsGroup.text(chip.service.shortName)
            name.foreground = (chip.isOn ? WindowsTheme.text : WindowsTheme.secondaryText).brush
            var words: [FrameworkElement] = [mark, name]
            if !chip.note.isEmpty { words.append(SettingsGroup.text(chip.note)) }
            button.content = ConnectorSetupParts.line(spacing: 5, words)
            button.padding = Thickness(left: 9, top: 3, right: 9, bottom: 3)
            ConnectorSetupParts.enable(button, chip.canPress)
            button.click.addHandler { [weak self] _, _ in
                guard let self, self.chipPlaces[chip.service, default: NewPlace()].takesPress else { return }
                self.chipPlaces[chip.service, default: NewPlace()].appear()
                Task { await self.center.setService(chip.service, on: !chip.isOn, account: self.id) }
            }
            KeptKeyboard.name(button, "service \(chip.service.rawValue)")
            try? AutomationProperties.setName(button, chip.service.name + ", " + chip.value)
            try? ToolTipService.setToolTip(button, chip.help)
            return button
        }

        func leave() { calendarWork?.cancel() }

        func leavePage() {
            leave()
            work?.leave()
        }

        private func close() {
            KeptKeyboard.handOn(from: extra, to: moreButton)
            leave()
            work?.cancel()
            entry = nil
            appPassword = nil
            work = nil
            extra.children.clear()
            ConnectorSetupParts.show(extra, when: false)
        }

        private func isShowing(_ work: ConnectorWork?) -> Bool { work != nil && self.work === work }

        private func open(_ contents: [UIElement]) {
            extra.children.clear()
            extra.children.append(ConnectorSetupParts.card(contents))
            ConnectorSetupParts.show(extra, when: true)
        }

        private func askRemoval() {
            guard let row = drawn else { return }
            close()
            let remove = SettingsGroup.button(L10n.string("Remove")) { [weak self] in
                guard let self else { return }
                self.center.removeAccount(self.id)
            }
            open([
                SettingsGroup.text(L10n.format("Remove %@?", row.name), isTitle: true),
                SettingsGroup.text(L10n.string("Tasks stop using its services, and Yardlet signs out of the account.")),
                ConnectorSetupParts.ending(StackPanel(), [
                    SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.close() }, remove
                ])
            ])
        }

        private func showInMail() {
            guard let address = drawn?.account.address, let gmail = MailServerPreset.preset(id: "gmail") else { return }
            close()
            let work = ConnectorWork()
            self.work = work
            let password = ConnectorField(L10n.string("App password"), isSecret: true, placeholder: "xxxx xxxx xxxx xxxx",
                                          label: .above)
            appPassword = password
            let send: @MainActor () -> Void = { [weak self, weak work, center] in
                let entered = gmail.normalizedPassword(self?.appPassword?.text ?? "")
                guard !entered.isEmpty else { return }
                work?.run(for: address) { [weak self, weak work] in
                    do {
                        _ = try await center.addMailAccount(address: address, password: entered, settings: gmail.settings(for: address),
                                                            name: L10n.string(gmail.name))
                    } catch {
                        throw MailFailure(kind: .unavailable, message: MailAccountDraft.explanation(for: error, preset: gmail))
                    }
                    guard let self, self.isShowing(work) else { return }
                    self.appPassword?.text = ""
                    self.close()
                }
            }
            let connect = ConversationStyle.prominentButton(L10n.string("Connect"), action: send)
            ConnectorSetupParts.confirm([password], with: connect, send)
            let update: @MainActor () -> Void = { [weak self] in
                let entered = gmail.normalizedPassword(self?.appPassword?.text ?? "")
                ConnectorSetupParts.enable(connect, !entered.isEmpty && self?.work?.isBusy == false)
            }
            password.onChange = update
            work.onChange = update
            update()
            password.focusWhenShown()
            var contents: [UIElement] = [
                SettingsGroup.text(L10n.string("Show in Mail"), isTitle: true),
                SettingsGroup.text(L10n.string("Google signs agent tools and Mail in separately. A Google app password adds this account to Mail without Google Cloud; for a Workspace account, the administrator allows 2-Step Verification and app passwords.")),
                SettingsGroup.text(address, selectable: true), password.view
            ]
            if let url = gmail.appPasswordURL(for: address) {
                contents.append(ConnectorSetupParts.link(L10n.string("Create app password"), url: url))
            }
            contents.append(ConnectorSetupParts.ending(work.problem, [
                work.ring, SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.close() }, connect
            ]))
            open(contents)
        }

        private func signInToCalendar() {
            close()
            let work = ConnectorWork()
            self.work = work
            calendarWork = work
            let cancel = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.close() }
            let close = SettingsGroup.button(L10n.string("Close")) { [weak self] in self?.close() }
            work.onChange = { [weak work] in
                ConnectorSetupParts.show(cancel, when: work?.isBusy == true)
                ConnectorSetupParts.show(close, when: work?.isBusy != true)
            }
            open([
                SettingsGroup.text(L10n.string("Sign in to Google for Yardlet Calendar"), isTitle: true),
                ConnectorSetupParts.ending(work.problem, [work.ring, cancel, close])
            ])
            work.run { [weak self, weak work] in
                guard let self else { return }
                try await self.center.signInGoogleCalendarUI(account: self.id)
                if self.isShowing(work) { self.close() }
            }
        }

        private func editClient() {
            guard let row = drawn else { return }
            close()
            let entry = GoogleClientEntry(clientID: row.account.services.first?.googleOAuthClientID ?? "")
            self.entry = entry
            let work = ConnectorWork()
            self.work = work
            let send: @MainActor () -> Void = { [weak self, weak work] in
                guard let draft = self?.entry?.draft, draft.valid else { return }
                work?.run(for: row.name) { [weak self, weak work] in
                    guard let self else { return }
                    try await self.center.saveGoogleClient(account: self.id, clientID: draft.id, secret: draft.secret)
                    try Task.checkCancellation()
                    if let first = self.drawn?.enabled.first { self.center.reconnect(first.id) }
                    if self.isShowing(work) { self.close() }
                }
            }
            let save = ConversationStyle.prominentButton(row.enabled.isEmpty ? L10n.string("Save") : L10n.string("Reconnect"),
                                                         action: send)
            entry.confirm(with: save, send)
            let update: @MainActor () -> Void = { [weak entry, weak work] in
                ConnectorSetupParts.enable(save, entry?.draft.valid == true && work?.isBusy == false)
            }
            entry.onChange = update
            work.onChange = update
            update()
            entry.id.focusWhenShown()
            open([
                GoogleClientEntry.personalMode(), entry.view,
                ConnectorSetupParts.ending(work.problem, [
                    work.ring, SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.close() }, save
                ])
            ])
        }
    }
}
