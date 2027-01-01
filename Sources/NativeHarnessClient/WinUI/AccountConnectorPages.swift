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
    private let calendarCancel = SettingsGroup.button(L10n.string("Cancel")) {}
    private let calendarLine: StackPanel
    private let accounts: ConnectorAccountList
    private let signIn: Button
    private let save: Button
    private let remove: Button
    private let question: ConnectorQuestion
    private let sharedSignIn: Button
    private let savedID = ConnectorSetupParts.code("")
    private var personalServices = Set(LocalConnectorService.googleDefaults)
    private var sharedServices: Set<LocalConnectorService>

    init(center: ConnectorCenter, service: LocalConnectorService?, openMail: @escaping @MainActor () -> Void) {
        self.center = center
        accounts = ConnectorAccountList(center: center, provider: .google)
        calendarLine = ConnectorSetupParts.line([calendar, calendarWork.ring, calendarCancel])
        sharedServices = service.map { [$0] } ?? Set(LocalConnectorService.googleDefaults)
        signIn = ConversationStyle.prominentButton(L10n.string("Sign in with Google")) {}
        save = SettingsGroup.button(L10n.string("Save")) {}
        remove = SettingsGroup.button(L10n.string("Remove the Google OAuth app")) {}
        question = ConnectorQuestion(from: remove)
        sharedSignIn = SettingsGroup.button(L10n.string("Sign in with Google")) {}
        sharedSignIn.horizontalAlignment = .left

        view.children.append(ConnectorSetupParts.heading(L10n.string("Agent tools")))
        view.children.append(GoogleClientEntry.personalMode())
        view.children.append(personal.view)
        view.children.append(ConnectorSetupParts.services(
            LocalConnectorService.googleDefaults, chosen: personalServices
        ) { [weak self] service, isOn in
            if isOn { self?.personalServices.insert(service) } else { self?.personalServices.remove(service) }
            self?.refresh()
        })
        view.children.append(ConnectorSetupParts.line([signIn, work.ring]))
        view.children.append(work.problem)
        view.children.append(accounts.view)
        view.children.append(sharedSetup(isOpen: service == .googleAds || service == .googleAnalytics))
        view.children.append(CalendarParts.rule())
        view.children.append(ConnectorSetupParts.heading(L10n.string("Yardlet Calendar and Mailbox")))
        view.children.append(calendarLine)
        view.children.append(calendarWork.problem)
        view.children.append(ConnectorSetupParts.link(L10n.string("Add a mail account with an app password (IMAP)"), action: openMail))
        listen()
    }

    private func sharedSetup(isOpen: Bool) -> StackPanel {
        ConnectorSetupParts.shorten(savedID)
        let services = ConnectorSetupParts.services(
            LocalConnectorService.google, chosen: sharedServices
        ) { [weak self] service, isOn in
            if isOn { self?.sharedServices.insert(service) } else { self?.sharedServices.remove(service) }
            self?.refresh()
        }
        let title = L10n.string("Shared app for Workspace, Analytics, or Ads")
        let contents = ConnectorSetupParts.column([
            SettingsGroup.text(L10n.string("For Workspace agent tools, select AI-powered agent when creating the desktop client. Use an Internal app for accounts in your organization.")),
            ConnectorSetupParts.line(spacing: 14, [
                ConnectorSetupParts.link(L10n.string("Enable APIs"), url: ConnectorSetupAssistant.googleAPIs),
                ConnectorSetupParts.link(L10n.string("Create client"), url: ConnectorSetupAssistant.googleClients)
            ]),
            savedID, shared.view, ConnectorSetupParts.line([save, remove]), question.view, services, sharedSignIn
        ])
        return ConnectorSetupParts.fold(SettingsGroup.text(title, isTitle: true), name: title, isOpen: isOpen, contents)
    }

    private func listen() {
        personal.onChange = { [weak self] in self?.refresh() }
        shared.onChange = { [weak self] in self?.refresh() }
        work.onChange = { [weak self] in self?.refresh() }
        calendarWork.onChange = { [weak self] in self?.refresh() }
        calendar.click.addHandler { [weak self] _, _ in
            self?.calendarWork.run { [weak self] in try await self?.center.signInGoogleCalendarUI() }
        }
        calendarCancel.click.addHandler { [weak self] _, _ in self?.calendarWork.cancel() }
        personal.id.focusWhenShown()
        signIn.click.addHandler { [weak self] _, _ in self?.addAccount() }
        personal.confirm(with: signIn) { [weak self] in self?.addAccount() }
        save.click.addHandler { [weak self] _, _ in self?.saveShared() }
        remove.click.addHandler { [weak self] _, _ in
            self?.question.ask(L10n.string("Remove the Google OAuth app?"),
                               L10n.string("Its client ID and secret are deleted from this computer."),
                               action: L10n.string("Remove")) {
                self?.work.run(for: "Google") { [weak self] in try await self?.center.removeGoogleApp() }
            }
        }
        sharedSignIn.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            _ = self.center.addAccount(services: self.sharedServices)
        }
    }

    func leave() {
        work.leave()
        calendarWork.cancel()
        accounts.leave()
    }

    func refresh() {
        accounts.refresh()
        let saved = center.googleAppClientID
        ConnectorSetupParts.enable(signIn, personal.draft.valid && !personalServices.isEmpty, during: work, or: personal.id.input)
        ConnectorSetupParts.show(savedID, when: saved != nil)
        savedID.text = saved ?? ""
        ConnectorSetupParts.show(calendarLine, when: center.googleBuiltInApp != nil)
        PressUnderWay.show(calendarWork.isBusy, on: calendar)
        if !calendarWork.isBusy, calendarCancel.focusState != .unfocused { WindowKeyboard.give(to: calendar) }
        ConnectorSetupParts.show(calendarCancel, when: calendarWork.isBusy)
        ConnectorSetupParts.enable(save, shared.draft.valid, during: work, or: shared.id.input)
        ConnectorSetupParts.enable(remove, saved != nil, during: work, or: shared.id.input)
        ConnectorSetupParts.show(remove, when: saved != nil || work.isBusy && remove.visibility == .visible)
        sharedSignIn.isEnabled = saved != nil && !sharedServices.isEmpty && !work.isBusy
    }

    private func addAccount() {
        let draft = personal.draft
        let services = personalServices
        work.run(for: "Google") { [weak self] in
            guard let self else { return }
            guard try await self.center.addGoogleAccount(services: services, clientID: draft.id, secret: draft.secret) != nil else {
                throw GoogleSignInError.needsOwnApp(Array(services))
            }
            self.personal.clear(draft)
        }
    }

    private func saveShared() {
        let draft = shared.draft
        work.run(for: "Google") { [weak self] in
            guard let self else { return }
            try await self.center.saveGoogleApp(clientID: draft.id, secret: draft.secret)
            self.shared.clear(draft)
        }
    }
}

@MainActor
final class MicrosoftConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 14)
    private let center: ConnectorCenter
    private let accounts: ConnectorAccountList
    private let clientID = ConnectorField(L10n.string("Application (client) ID")) {
        ConnectorSetupAssistant.validateMicrosoftClientID($0)
    }
    private let tenant = ConnectorField(L10n.string("Directory ID (optional)")) {
        ConnectorSetupAssistant.validateMicrosoftTenant($0)
    }
    private let intro = StackPanel()
    private let savedApp: Grid
    private let savedWords = ConnectorSetupParts.code("")
    private let showSteps = ConnectorSetupParts.wordButton("") {}
    private let change = SettingsGroup.button(L10n.string("Change…")) {}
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
            ConnectorSetupParts.pair(clientID, tenant),
            ConnectorSetupParts.ending(StackPanel(), [cancel, save])
        ])
        let more = ConnectorSetupParts.more(L10n.string("More for the Microsoft app"))
        ConnectorSetupParts.shorten(savedWords)
        let mark = ConnectorSetupParts.seal()
        mark.minWidth = 18
        savedApp = ConnectorIcon.leading(mark, ConnectorSetupParts.ending(ConnectorSetupParts.column(spacing: 1, [
            SettingsGroup.text(L10n.string("Microsoft app saved"), isTitle: true), savedWords
        ]), [showSteps, change, more]))
        savedApp.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
        try? AutomationProperties.setName(savedApp, L10n.string("Microsoft app"))
        let accountPart = ConnectorSetupParts.column()
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up Microsoft 365"), lead: savedApp, contents: [.msClient: entry, .msSignIn: accountPart],
            canMark: { [weak self] in $0 != .msClient && $0 != .msSignIn && self?.center.microsoftApp == nil },
            hides: { [weak self] in self?.hides($0) == true }, make: { [weak self] in self?.assistant })
        self.steps = steps
        fill(accountPart)
        view.children.append(intro)
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(L10n.string("A work or school organization may let only apps its administrator approved read mail, calendars, and chats. If Microsoft asks for an administrator's approval, ask them to grant it, or register this app in your organization.")))
        ownApp.children.append(ConnectorSetupParts.link(L10n.string("Use a Microsoft app of your own…")) { [weak self] in
            self?.edit(fresh: true)
        })
        view.children.append(ownApp)
        view.children.append(Self.permissions())
        listen(more: more)
    }

    private func fill(_ part: StackPanel) {
        part.children.append(accounts.view)
        let checks = center.signInServices(.microsoft).map { service in
            ConnectorSetupParts.check(service.shortName, isOn: services.contains(service), name: service.name) {
                [weak self] isOn in
                if isOn { self?.services.insert(service) } else { self?.services.remove(service) }
                self?.refresh()
            }
        }
        part.children.append(ConnectorSetupParts.ending(WrappingRow(spacing: 10, checks).view, [signIn]))
        part.children.append(needsApp)
    }

    private func listen(more: Button) {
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
        let menu = DesignMenus.menu(of: .settingsLook)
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
        accounts.refresh()
        savedWords.text = [center.microsoftApp?.clientID, center.microsoftApp?.tenant].compactMap { $0 }.joined(separator: " · ")
        ConnectorSetupParts.show(savedApp, when: hasApp && !isEditing)
        steps?.refresh()
        showSteps.content = showsSteps ? L10n.string("Hide steps") : L10n.string("Setup steps")
        ConnectorSetupParts.show(entry, when: !hasApp || isEditing)
        ConnectorSetupParts.show(cancel, when: isEditing)
        ConnectorSetupParts.enable(save, clientID.isValid && tenant.validation.message == nil)
        let canSignIn = center.canSignIn(with: .microsoft)
        let words = center.microsoftAccounts.isEmpty ? L10n.string("Sign in with Microsoft")
            : L10n.string("Add another Microsoft account")
        signIn.content = words
        try? AutomationProperties.setName(signIn, words)
        ConnectorSetupParts.enable(signIn, canSignIn && !services.isDisjoint(with: center.signInServices(.microsoft)))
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
        try? view.updateLayout()
        _ = try? clientID.input.focus(.programmatic)
    }

    private func finishEditing(keepsSteps: Bool) {
        isEditing = false
        if !keepsSteps { showsSteps = false }
        clientID.text = ""
        tenant.text = ""
        refresh()
        try? view.updateLayout()
        _ = try? (hasApp ? change : KeptKeyboard.controls(in: ownApp).first)?.focus(.programmatic)
    }

    private static func permissions() -> StackPanel {
        let column = ConnectorSetupParts.column(spacing: 4, [
            ConnectorSetupParts.smallHeading(L10n.string("What Yardlet asks Microsoft for"))
        ])
        for service in LocalConnectorService.microsoft {
            let row = Grid()
            row.columnSpacing = 8
            SidebarStyle.columns(row, [SidebarStyle.words(72, size: 12), SidebarStyle.star])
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
