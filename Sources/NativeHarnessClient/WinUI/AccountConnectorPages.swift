import Foundation
import UWP
import WinUI

@MainActor
final class GoogleConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 12)
    private let center: ConnectorCenter
    private let personal = GoogleClientEntry()
    private let shared = GoogleClientEntry()
    private let work = ConnectorWork()
    private let calendar = SettingsGroup.button(L10n.string("Sign in to Google for Yardlet Calendar")) {}
    private let calendarWork = ConnectorWork()
    private let accounts: ConnectorAccountList
    private let signIn: Button
    private let save: Button
    private let remove: Button
    private let sharedSignIn: Button
    private let savedID = ConnectorSetupParts.code("")
    private var personalServices = Set(LocalConnectorService.googleDefaults)
    private var sharedServices: Set<LocalConnectorService>

    init(center: ConnectorCenter, service: LocalConnectorService?, openMail: @escaping @MainActor () -> Void) {
        self.center = center
        accounts = ConnectorAccountList(center: center, provider: .google)
        sharedServices = service.map { [$0] } ?? Set(LocalConnectorService.googleDefaults)
        signIn = ConversationStyle.prominentButton(L10n.string("Sign in with Google")) {}
        save = SettingsGroup.button(L10n.string("Save")) {}
        remove = SettingsGroup.button(L10n.string("Remove the Google OAuth app")) {}
        sharedSignIn = SettingsGroup.button(L10n.string("Sign in with Google")) {}
        for button in [signIn, sharedSignIn] { button.horizontalAlignment = .left }

        view.children.append(ConnectorSetupParts.heading(L10n.string("Agent tools")))
        view.children.append(GoogleClientEntry.personalMode())
        view.children.append(personal.view)
        view.children.append(ConnectorSetupParts.services(
            LocalConnectorService.googleDefaults, chosen: personalServices
        ) { [weak self] service, isOn in
            if isOn { self?.personalServices.insert(service) } else { self?.personalServices.remove(service) }
            self?.refresh()
        })
        view.children.append(ConnectorSetupParts.ending(StackPanel(), [work.ring, signIn]))
        view.children.append(work.problem)
        view.children.append(accounts.view)
        view.children.append(sharedSetup(isOpen: service == .googleAds || service == .googleAnalytics))
        view.children.append(CalendarParts.rule())
        view.children.append(ConnectorSetupParts.heading(L10n.string("Yardlet Calendar and Mailbox")))
        view.children.append(ConnectorSetupParts.line([calendar, calendarWork.ring]))
        view.children.append(calendarWork.problem)
        view.children.append(ConnectorSetupParts.link(L10n.string("Add a mail account with an app password (IMAP)"), action: openMail))
        listen()
    }

    private func sharedSetup(isOpen: Bool) -> Expander {
        savedID.textWrapping = .noWrap
        savedID.textTrimming = .characterEllipsis
        let services = ConnectorSetupParts.services(
            LocalConnectorService.google, chosen: sharedServices
        ) { [weak self] service, isOn in
            if isOn { self?.sharedServices.insert(service) } else { self?.sharedServices.remove(service) }
            self?.refresh()
        }
        let expander = Expander()
        expander.header = L10n.string("Shared app for Workspace, Analytics, or Ads")
        expander.isExpanded = isOpen
        expander.horizontalAlignment = .stretch
        expander.horizontalContentAlignment = .stretch
        expander.content = ConnectorSetupParts.column([
            SettingsGroup.text(L10n.string("For Workspace agent tools, select AI-powered agent when creating the desktop client. Use an Internal app for accounts in your organization.")),
            ConnectorSetupParts.line(spacing: 14, [
                ConnectorSetupParts.link(L10n.string("Enable APIs"), url: ConnectorSetupAssistant.googleAPIs),
                ConnectorSetupParts.link(L10n.string("Create client"), url: ConnectorSetupAssistant.googleClients)
            ]),
            savedID, shared.view, ConnectorSetupParts.line([save, remove]), services, sharedSignIn
        ])
        return expander
    }

    private func listen() {
        personal.onChange = { [weak self] in self?.refresh() }
        shared.onChange = { [weak self] in self?.refresh() }
        work.onChange = { [weak self] in self?.refresh() }
        calendarWork.onChange = { [weak self] in self?.refresh() }
        calendar.click.addHandler { [weak self] _, _ in
            self?.calendarWork.run { [weak self] in try await self?.center.signInGoogleCalendarUI() }
        }
        personal.id.focusWhenShown()
        signIn.click.addHandler { [weak self] _, _ in self?.addAccount() }
        personal.confirm(with: signIn) { [weak self] in self?.addAccount() }
        save.click.addHandler { [weak self] _, _ in self?.saveShared() }
        remove.click.addHandler { [weak self] _, _ in
            self?.work.run { [weak self] in try await self?.center.removeGoogleApp() }
        }
        sharedSignIn.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            _ = self.center.addAccount(services: self.sharedServices)
        }
    }

    func refresh() {
        accounts.refresh()
        let saved = center.googleAppClientID
        ConnectorSetupParts.enable(signIn, personal.draft.valid && !personalServices.isEmpty && !work.isBusy)
        ConnectorSetupParts.show(savedID, when: saved != nil)
        savedID.text = saved ?? ""
        ConnectorSetupParts.show(calendar, when: center.googleBuiltInApp != nil)
        calendar.isEnabled = !calendarWork.isBusy
        save.isEnabled = shared.draft.valid && !work.isBusy
        remove.isEnabled = !work.isBusy
        ConnectorSetupParts.show(remove, when: saved != nil)
        sharedSignIn.isEnabled = saved != nil && !sharedServices.isEmpty && !work.isBusy
    }

    private func addAccount() {
        let draft = personal.draft
        let services = personalServices
        work.run { [weak self] in
            guard let self else { return }
            guard try await self.center.addGoogleAccount(services: services, clientID: draft.id, secret: draft.secret) != nil else {
                throw GoogleSignInError.needsOwnApp(Array(services))
            }
            self.personal.clear()
        }
    }

    private func saveShared() {
        let draft = shared.draft
        work.run { [weak self] in
            guard let self else { return }
            try await self.center.saveGoogleApp(clientID: draft.id, secret: draft.secret)
            self.shared.clear()
        }
    }
}

@MainActor
final class MicrosoftConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 12)
    private let center: ConnectorCenter
    private let accounts: ConnectorAccountList
    private let clientID = ConnectorField(L10n.string("Application (client) ID")) {
        ConnectorSetupAssistant.validateMicrosoftClientID($0)
    }
    private let tenant = ConnectorField(L10n.string("Directory ID (optional)")) {
        ConnectorSetupAssistant.validateMicrosoftTenant($0)
    }
    private let intro = StackPanel()
    private let savedApp: Border
    private let savedWords = ConnectorSetupParts.code("")
    private let showSteps = SettingsGroup.button("") {}
    private let entry: StackPanel
    private let cancel = SettingsGroup.button(L10n.string("Cancel")) {}
    private let save = ConversationStyle.prominentButton(L10n.string("Save")) {}
    private let signIn = ConversationStyle.prominentButton(L10n.string("Sign in with Microsoft")) {}
    private let needsApp = SettingsGroup.text(L10n.string("Save the Microsoft app first."))
    private let ownApp = ConnectorSetupParts.column(spacing: 0)
    private var services: Set<LocalConnectorService>
    private var isEditing = false
    private var showsSteps = false
    private var explainsBuiltIn: Bool?
    private var steps: ConnectorSetupSteps?

    init(center: ConnectorCenter, service: LocalConnectorService?) {
        self.center = center
        accounts = ConnectorAccountList(center: center, provider: .microsoft)
        services = Set([.outlookMail, .outlookCalendar, .oneDrive]).union(service.map { [$0] } ?? [])
        entry = ConnectorSetupParts.column([
            ConnectorSetupParts.columns([clientID.view, tenant.view], count: 2),
            ConnectorSetupParts.ending(StackPanel(), [cancel, save])
        ])
        let change = SettingsGroup.button(L10n.string("Change…")) {}
        let more = Button()
        savedWords.textWrapping = .noWrap
        savedWords.textTrimming = .characterEllipsis
        savedApp = ConnectorSetupParts.card([
            ConnectorSetupParts.ending(ConnectorSetupParts.column(spacing: 2, [
                SettingsGroup.text(L10n.string("Microsoft app saved"), isTitle: true), savedWords
            ]), [showSteps, change, more])
        ])
        try? AutomationProperties.setName(savedApp, L10n.string("Microsoft app"))
        let accountPart = ConnectorSetupParts.column()
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up Microsoft 365"), contents: [.msClient: entry, .msSignIn: accountPart],
            canMark: { [weak self] in $0 != .msClient && $0 != .msSignIn && self?.center.microsoftApp == nil },
            hides: { [weak self] in self?.hides($0) == true }, make: { [weak self] in self?.assistant })
        self.steps = steps
        fill(accountPart)
        view.children.append(intro)
        view.children.append(savedApp)
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(L10n.string("A work or school organization may let only apps its administrator approved read mail, calendars, and chats. If Microsoft asks for an administrator's approval, ask them to grant it, or register this app in your organization.")))
        ownApp.children.append(ConnectorSetupParts.link(L10n.string("Use a Microsoft app of your own…")) { [weak self] in
            self?.edit(fresh: true)
        })
        view.children.append(ownApp)
        view.children.append(Self.permissions())
        listen(change: change, more: more)
    }

    private func fill(_ part: StackPanel) {
        part.children.append(accounts.view)
        part.children.append(ConnectorSetupParts.services(
            center.signInServices(.microsoft), chosen: services
        ) { [weak self] service, isOn in
            if isOn { self?.services.insert(service) } else { self?.services.remove(service) }
            self?.refresh()
        })
        needsApp.verticalAlignment = .center
        part.children.append(ConnectorSetupParts.ending(needsApp, [signIn]))
    }

    private func listen(change: Button, more: Button) {
        clientID.onChange = { [weak self] in self?.refresh() }
        tenant.onChange = { [weak self] in self?.refresh() }
        change.click.addHandler { [weak self] _, _ in self?.edit(fresh: false) }
        showSteps.click.addHandler { [weak self] _, _ in
            self?.showsSteps.toggle()
            self?.refresh()
        }
        cancel.click.addHandler { [weak self] _, _ in self?.finishEditing(keepsSteps: true) }
        save.click.addHandler { [weak self] _, _ in self?.saveApp() }
        ConnectorSetupParts.confirm([clientID, tenant], with: save) { [weak self] in self?.saveApp() }
        signIn.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            _ = self.center.addAccount(services: self.services)
        }
        more.content = ComposerParts.glyph("\u{E712}", size: 14, color: WindowsTheme.text)
        try? AutomationProperties.setName(more, L10n.string("More for the Microsoft app"))
        let menu = MenuFlyout()
        let remove = MenuFlyoutItem()
        remove.text = L10n.string("Remove the Microsoft app")
        remove.click.addHandler { [weak self] _, _ in self?.center.removeMicrosoftApp() }
        menu.items.append(remove)
        more.flyout = menu
    }

    private var hasApp: Bool { center.microsoftApp != nil }
    private var usesBuiltInApp: Bool { center.microsoftBuiltInApp != nil && !hasApp && !isEditing }

    private var assistant: ConnectorSetupAssistant {
        .microsoft(opened: ConnectorSetupSteps.opened, appSaved: hasApp,
                   connectedAccounts: center.microsoftAccounts
                       .filter { $0.services.contains { $0.status == .connected } }.count,
                   builtIn: usesBuiltInApp)
    }

    private func hides(_ step: ConnectorSetupAssistant.StepID) -> Bool {
        step != .msSignIn && hasApp && !isEditing && !showsSteps
    }

    func refresh() {
        let builtIn = usesBuiltInApp
        if explainsBuiltIn != builtIn {
            explainsBuiltIn = builtIn
            intro.children.clear()
            intro.children.append(ConnectorSetupParts.info(builtIn
                ? L10n.string("Yardlet runs its own Outlook, OneDrive, and Teams servers on Microsoft Graph and signs in with its own Microsoft app. Personal accounts have Outlook and OneDrive; Teams needs a work or school account.")
                : L10n.string("Yardlet runs its own Outlook, OneDrive, and Teams servers on Microsoft Graph with one Microsoft app of yours. Personal accounts have Outlook and OneDrive; Teams needs a work or school account.")))
        }
        steps?.refresh()
        accounts.refresh()
        savedWords.text = [center.microsoftApp?.clientID, center.microsoftApp?.tenant].compactMap { $0 }.joined(separator: " · ")
        ConnectorSetupParts.show(savedApp, when: hasApp && !isEditing)
        showSteps.content = showsSteps ? L10n.string("Hide steps") : L10n.string("Setup steps")
        ConnectorSetupParts.show(entry, when: !hasApp || isEditing)
        ConnectorSetupParts.show(cancel, when: isEditing)
        ConnectorSetupParts.enable(save, clientID.isValid && tenant.validation.message == nil)
        let canSignIn = center.canSignIn(with: .microsoft)
        let words = center.microsoftAccounts.isEmpty ? L10n.string("Sign in with Microsoft")
            : L10n.string("Add another Microsoft account")
        signIn.content = words
        try? AutomationProperties.setName(signIn, words)
        ConnectorSetupParts.enable(signIn, canSignIn && !services.isEmpty)
        ConnectorSetupParts.show(needsApp, when: !canSignIn)
        ConnectorSetupParts.show(ownApp, when: builtIn)
    }

    private func saveApp() {
        center.saveMicrosoftApp(clientID: clientID.text, tenant: tenant.text)
        finishEditing(keepsSteps: false)
    }

    private func edit(fresh: Bool) {
        let app = fresh ? nil : center.microsoftApp
        clientID.text = app?.clientID ?? ""
        tenant.text = app.map { $0.tenant == MicrosoftOAuth.commonTenant ? "" : $0.tenant } ?? ""
        isEditing = true
        showsSteps = true
        refresh()
    }

    private func finishEditing(keepsSteps: Bool) {
        isEditing = false
        if !keepsSteps { showsSteps = false }
        clientID.text = ""
        tenant.text = ""
        refresh()
    }

    private static func permissions() -> StackPanel {
        let column = ConnectorSetupParts.column(spacing: 4, [
            SettingsGroup.text(L10n.string("What Yardlet asks Microsoft for"), isTitle: true)
        ])
        for service in LocalConnectorService.microsoft {
            let row = Grid()
            row.columnSpacing = 8
            SidebarStyle.columns(row, [SidebarStyle.pixels(72), SidebarStyle.star])
            row.children.append(SettingsGroup.text(service.shortName))
            let scopes = ConnectorSetupParts.code(service.scopes.joined(separator: " "))
            try? Grid.setColumn(scopes, 1)
            row.children.append(scopes)
            column.children.append(row)
        }
        let always = SettingsGroup.text(L10n.string("With every account: offline_access and User.Read, to stay signed in and know whose account it is."))
        always.foreground = WindowsTheme.tertiaryText.brush
        column.children.append(always)
        return column
    }
}
