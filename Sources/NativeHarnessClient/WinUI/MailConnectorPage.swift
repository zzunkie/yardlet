import Foundation
import UWP
import WinUI

@MainActor
final class MailConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 14)
    private let center: ConnectorCenter
    private let accounts = StackPanel()
    private let service = ComboBox()
    private let ownSignIn = SettingsGroup.text("")
    private let gmail = SettingsGroup.text(MailAccountWords.gmail)
    private let address = ConnectorField(L10n.string("Email address"), placeholder: "name@example.com",
                                         label: .beside(MailConnectorPage.labelWidth))
    private let password = ConnectorField(L10n.string("App password"), isSecret: true,
                                          label: .beside(MailConnectorPage.labelWidth))
    private let create = ConnectorSetupParts.button(L10n.string("Create app password"), glyph: ConnectorSetupParts.outside) {}
    private let servers = ConnectorSetupParts.code("")
    private let imap = MailServerEntry(name: L10n.string("IMAP server"), port: L10n.string("IMAP port"), host: "imap.example.com")
    private let smtp = MailServerEntry(name: L10n.string("SMTP server"), port: L10n.string("SMTP port"), host: "smtp.example.com")
    private let user = ConnectorField(L10n.string("User name"),
                                      placeholder: L10n.string("The address, unless the service says otherwise"),
                                      label: .beside(MailConnectorPage.labelWidth))
    private let other: StackPanel
    private let work = ConnectorWork()
    private let connect = ConversationStyle.prominentButton(L10n.string("Connect")) {}
    private var draft = MailAccountDraft()
    private var shownService: String?
    private var lines: [ConnectorManageRow] = []
    private var steps: ConnectorSetupSteps?

    fileprivate static var labelWidth: Double { TextScale.shared.value.width(110, holding: 12, atMost: 200) }
    private static let services = MailServerPreset.all.map { (id: $0.id, name: L10n.string($0.name)) }
        + [(id: MailAccountDraft.otherID, name: L10n.string("Other IMAP server"))]

    init(center: ConnectorCenter) {
        self.center = center
        other = ConnectorSetupParts.column([imap.view, smtp.view, user.view])
        imap.show(host: draft.custom.imapHost, port: draft.custom.imapPort, security: draft.custom.imapSecurity)
        smtp.show(host: draft.custom.smtpHost, port: draft.custom.smtpPort, security: draft.custom.smtpSecurity)
        for item in Self.services { service.items.append(item.name) }
        service.placeholderText = L10n.string("Choose a service")
        service.minWidth = 220
        try? AutomationProperties.setName(service, L10n.string("Mail service"))
        ownSignIn.foreground = ComposerParts.orange.brush
        ConnectorSetupParts.compact(service)
        create.horizontalAlignment = .left
        create.margin = Thickness(left: Self.labelWidth + 8, top: -2, right: 0, bottom: 0)
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up a mail account"),
            contents: [
                .mailAccount: ConnectorSetupParts.column([address.view, password.view, create, servers, other]),
                .mailConnect: ConnectorSetupParts.column(spacing: 6, [
                    ConnectorSetupParts.line([connect, work.ring]), work.problem
                ])
            ],
            canMark: { ConnectorSetupAssistant.mailServiceSteps.contains($0) },
            make: { [weak self] in self?.draft.assistant(opened: ConnectorSetupSteps.opened) })
        self.steps = steps
        view.children.append(ConnectorSetupParts.info(MailAccountWords.intro))
        view.children.append(accounts)
        view.children.append(SettingsGroup.row(title: L10n.string("Mail service"), control: service).row)
        view.children.append(ownSignIn)
        view.children.append(gmail)
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(MailAccountWords.removing))
        listen()
    }

    private func listen() {
        address.focusWhenShown()
        address.onChange = { [weak self] in self?.typed() }
        password.onChange = { [weak self] in self?.typed() }
        user.onChange = { [weak self] in self?.typed() }
        imap.onChange = { [weak self] in self?.typed() }
        smtp.onChange = { [weak self] in self?.typed() }
        work.onChange = { [weak self] in self?.refresh() }
        service.selectionChanged.addHandler { [weak self] _, _ in self?.chooseService() }
        create.click.addHandler { [weak self] _, _ in self?.createPassword() }
        connect.click.addHandler { [weak self] _, _ in self?.addAccount() }
        ConnectorSetupParts.confirm([address, password, user], with: connect) { [weak self] in self?.addAccount() }
        for server in [imap, smtp] { server.onSubmit = { [weak self] in self?.addAccount() } }
    }

    func leave() { work.leave() }

    func refresh() {
        listAccounts()
        let chosen = Self.services.firstIndex { $0.id == draft.presetID } ?? -1
        if Int(service.selectedIndex) != chosen { service.selectedIndex = Int32(chosen) }
        ConnectorSetupParts.show(draft.serviceOfItsOwn.map(MailAccountWords.serviceOfItsOwn), in: ownSignIn)
        let preset = draft.preset
        let isGmail = preset?.id == "gmail"
        ConnectorSetupParts.show(gmail, when: isGmail)
        ConnectorSetupParts.show(create, when: preset?.appPasswordURL(for: draft.trimmedAddress) != nil)
        let places = isGmail ? preset.map(MailAccountWords.servers) : nil
        servers.text = places ?? ""
        ConnectorSetupParts.show(servers, when: places != nil)
        ConnectorSetupParts.show(other, when: draft.isOther)
        steps?.title = lines.isEmpty ? L10n.string("Set up a mail account") : L10n.string("Add another mail account")
        steps?.refresh()
        ConnectorSetupParts.enable(connect, draft.isComplete, during: work, or: address.input)
    }

    private func listAccounts() {
        let records = center.connectors.filter { $0.localService == .imapMail }
        let kept = KeptKeyboard(in: accounts)
        if records.map(\.id) != lines.map(\.id) {
            accounts.children.clear()
            lines = records.map {
                ConnectorManageRow($0, name: $0.account ?? $0.name, service: $0.displayName == $0.name ? nil : $0.name,
                                   startsWithName: true, center: center)
            }
            if !lines.isEmpty {
                accounts.children.append(ConnectorSetupParts.list(lines.map(\.view), inset: 12, radius: 10))
            }
        }
        for (record, line) in zip(records, lines) { line.show(record) }
        if let kept, !kept.stays(in: accounts) { kept.restore(in: accounts, or: address.input) }
    }

    private func typed() {
        draft.address = address.text
        draft.password = password.text
        draft.custom.imapHost = imap.host
        draft.custom.imapPort = imap.port
        draft.custom.imapSecurity = imap.security
        draft.custom.smtpHost = smtp.host
        draft.custom.smtpPort = smtp.port
        draft.custom.smtpSecurity = smtp.security
        draft.custom.imapUsername = user.text
        changed()
    }

    private func chooseService() {
        let index = Int(service.selectedIndex)
        guard Self.services.indices.contains(index), Self.services[index].id != draft.presetID else { return }
        draft.chosenPreset = Self.services[index].id
        changed()
    }

    private func changed() {
        if shownService != draft.presetID {
            shownService = draft.presetID
            steps?.forgetMailSteps()
        }
        refresh()
    }

    private func createPassword() {
        guard let url = draft.preset?.appPasswordURL(for: draft.trimmedAddress) else { return }
        WindowsBrowser.openLink(url)
        if let step = draft.appPasswordStep { steps?.mark(step) }
    }

    private func addAccount() {
        typed()
        guard draft.isComplete else { return }
        let entered = draft
        work.run(for: entered.trimmedAddress) { [weak self] in
            guard let self else { return }
            try await entered.connect(in: self.center)
            self.typed()
            self.draft.clear(entered)
            if self.address.text != self.draft.address { self.address.text = self.draft.address }
            if self.password.text != self.draft.password { self.password.text = self.draft.password }
            self.changed()
        }
    }
}

@MainActor
private final class MailServerEntry {
    let view = ConnectorSetupParts.column()
    var onChange: @MainActor () -> Void = {}
    var onSubmit: @MainActor () -> Void = {}
    private let hostField: ConnectorField
    private let portField = TextBox()
    private let securityField = ComboBox()

    init(name: String, port: String, host: String) {
        hostField = ConnectorField(name, placeholder: host, label: .beside(MailConnectorPage.labelWidth))
        portField.width = TextScale.shared.value.width(70, holding: 13, atMost: 100)
        portField.maxLength = 5
        securityField.items.append("TLS")
        securityField.items.append("STARTTLS")
        for field in [portField, securityField] as [WinUI.Control] { ConnectorSetupParts.compact(field) }
        try? AutomationProperties.setName(portField, port)
        try? AutomationProperties.setName(securityField, port + ", TLS")
        let label = ConnectorField.label(port)
        label.width = MailConnectorPage.labelWidth
        view.children.append(hostField.view)
        view.children.append(ConnectorSetupParts.line([label, portField, securityField]))
        hostField.onChange = { [weak self] in self?.onChange() }
        hostField.onSubmit = { [weak self] in self?.onSubmit() }
        portField.textChanged.addHandler { [weak self] _, _ in self?.onChange() }
        securityField.selectionChanged.addHandler { [weak self] _, _ in self?.onChange() }
        ConnectorSetupParts.onEnter(portField) { [weak self] in
            self?.onSubmit()
            return true
        }
    }

    func show(host: String, port: Int, security: MailSocketSecurity) {
        hostField.text = host
        portField.text = String(port)
        securityField.selectedIndex = security == .tls ? 0 : 1
    }

    var host: String { hostField.text.trimmingCharacters(in: .whitespaces) }
    var port: Int { Int(portField.text.trimmingCharacters(in: .whitespaces)) ?? 0 }
    var security: MailSocketSecurity { securityField.selectedIndex == 1 ? .startTLS : .tls }
}
