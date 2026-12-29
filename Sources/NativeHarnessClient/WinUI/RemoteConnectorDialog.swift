import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteConnectorDialog {
    private let model: RemoteHostModel
    private let client: RemoteConnectorSetupClient
    private let doors: Doors
    private let log = QAEventLog.shared
    private let dialog = ContentDialog()
    private let search = TextBox()
    private lazy var searchRow = SearchRow.style(search, words: L10n.string("Search services"))
    private let services = ConnectorSetupParts.column(spacing: 2)
    private let page = Border()
    private let heading = SettingsGroup.text("")
    private var limits: TextBlock?
    private let back: Button
    private lazy var still = StillPlace([page, back], in: dialog)
    private let progress = StackPanel()
    private let ring = ConnectorSetupParts.ring()
    private let step = SettingsGroup.text("")
    private let code = StackPanel()
    private let codeWords = ConnectorSetupParts.code("")
    private let problem = ConnectorSetupParts.problem()
    private let connected = ConnectorStateLine()
    private let question = StackPanel()
    private let stage = Grid()
    private var form: RemoteConnectorForm
    private var drawn: Shape?
    private var shownTitle: String?
    private var fields: [ConnectorField] = []
    private var choice: Button?
    private var answer: (id: UUID, reply: CheckedContinuation<Bool, Never>)?
    private var generation = 0

    private static let width = 520.0
    private static let height = 380.0

    private struct Shape: Equatable {
        var service: String?
        var auth: RemoteConnectorForm.Authentication
        var isKept: Bool
    }

    private final class Doors {
        weak var dialog: RemoteConnectorDialog?
    }

    init(model: RemoteHostModel, reconnecting: ConnectorRecord? = nil, windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        let doors = Doors()
        self.doors = doors
        form = RemoteConnectorForm(reconnecting: reconnecting)
        client = model.makeConnectorSetupClient(userAgent: WindowsOAuthUserAgent(
            confirmation: { [weak doors] in await doors?.dialog?.confirms($0) ?? false },
            bringForward: { WindowsForeground.bring(windowHandle()) }))
        back = ConnectorSetupParts.back { [weak doors] in doors?.dialog?.showServices() }
        doors.dialog = self
    }

    func show(in owner: FrameworkElement, onClose: @escaping @MainActor () -> Void) {
        search.textChanged.addHandler { [weak self] _, _ in self?.drawServices() }
        search.loaded.addHandler { sender, _ in _ = try? (sender as? TextBox)?.focus(.programmatic) }
        ListKeys.move(in: services, from: search)
        makeProgress()
        page.margin = Thickness(left: 0, top: 0, right: 14, bottom: 0)
        KeyboardRest.prepare(page)
        let scroller = ScrollViewer()
        scroller.content = page
        scroller.maxHeight = Self.height
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        let head = ConnectorSetupParts.column(spacing: 10, [back, heading])
        stage.rowSpacing = 10
        MailParts.rows(stage, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let foot = ConnectorSetupParts.column(spacing: 10, [question, progress])
        for (row, part) in ([head, scroller, foot] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            stage.children.append(part)
        }
        stage.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        stage.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, self.goBack() else { return }
            args.handled = true
        }
        _ = dialog.resources?.insert("ContentDialogMaxWidth", Self.width + 80)
        dialog.content = stage
        dialog.defaultButton = .primary
        dialog.place(over: owner.xamlRoot)
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.connect()
        }
        follow()
        log.write("host connector setup: shown\(form.reconnecting == nil ? "" : " to reconnect")")
        Task {
            _ = try? await dialog.showAsync()?.get()
            generation += 1
            reply(false)
            client.cancel()
            form.clearCredentials()
            log.write("host connector setup: closed")
            onClose()
        }
    }

    private var existingID: String? { form.reconnecting?.id.uuidString ?? client.state?.connectorID }
    private var isFinished: Bool { client.state?.status == .connected }

    private func follow() {
        generation += 1
        let current = generation
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
    }

    private func refresh() {
        let isRunning = client.isRunning, isFinished = isFinished
        draw(Shape(service: form.selectedID, auth: form.auth, isKept: existingID != nil))
        if shownTitle != form.title {
            shownTitle = form.title
            dialog.title = form.title
            dialog.keepWordsWhole()
        }
        WholeWords.show(L10n.format("Connect a service on %@.", model.name), in: heading)
        if let limits { WholeWords.show(limitsText, in: limits) }
        let choosesService = form.reconnecting == nil
        ConnectorSetupParts.show(back, when: choosesService && form.selectedID != nil && !isRunning)
        for field in fields { field.isEnabled = !isRunning && !isFinished }
        choice?.isEnabled = !isRunning && !isFinished
        dialog.closeButtonText = L10n.string(isRunning ? "Cancel" : "Done")
        dialog.primaryButtonText = form.selectedID == nil ? "" : L10n.string(choosesService ? "Connect" : "Reconnect")
        dialog.isPrimaryButtonEnabled = canConnect
        dialog.defaultButton = isFinished ? .close : .primary
        if !isRunning, !isFinished { giveKeyboardBack() }
        ConnectorSetupParts.show(progress, when: isRunning || client.error != nil || isFinished)
        ConnectorSetupParts.show(ring, when: isRunning)
        ConnectorSetupParts.show(step, when: isRunning)
        WholeWords.show(L10n.string(client.state?.step?.kind == .callback ? "Finish signing in in your browser…"
                                    : "Connecting…"), in: step)
        ConnectorSetupParts.show(code, when: client.deviceCode != nil)
        codeWords.text = client.deviceCode ?? ""
        ConnectorSetupParts.show(client.error, in: problem)
        ConnectorSetupParts.show(connected.view, when: isFinished)
    }

    private var canConnect: Bool {
        !client.isRunning && !isFinished && form.canConnect(existingID: existingID)
    }

    private func connect() {
        for field in fields { field.onChange() }
        guard canConnect else { return }
        let existing = existingID
        log.write("host connector setup: \(form.selectedID ?? "none")")
        client.start(draft: form.draft(existingID: existing), connectorID: existing)
        form.clearCredentials()
        stage.isTabStop = true
        _ = try? stage.focus(.programmatic)
        drawn = nil
        follow()
    }

    private func giveKeyboardBack() {
        guard stage.isTabStop else { return }
        if stage.focusState != .unfocused {
            let first: WinUI.Control? = fields.first?.input ?? choice
            if let first { WindowKeyboard.give(to: first) } else { KeyboardRest.take(in: page) }
        }
        stage.isTabStop = false
    }

    private func choose(_ service: String) {
        still.appear()
        form.selectedID = service
        follow()
    }

    private func showServices() {
        guard form.reconnecting == nil, !client.isRunning else { return }
        still.appear()
        form.selectedID = nil
        form.clearCredentials()
        form.auth = .automatic
        client.reset()
        follow()
    }

    private func goBack() -> Bool {
        if form.selectedID != nil, form.reconnecting == nil, !client.isRunning {
            showServices()
            return true
        }
        guard form.selectedID == nil, !search.text.isEmpty else { return false }
        search.text = ""
        return true
    }
}

extension RemoteConnectorDialog {
    private func makeProgress() {
        code.spacing = 6
        code.children.append(SettingsGroup.text(L10n.string("Paste this code on GitHub's page:")))
        code.children.append(ConnectorSetupParts.line([
            codeWords, ConnectorSetupParts.copyButton(named: L10n.string("Copy the GitHub code")) { [weak self] in
                self?.client.deviceCode
            }
        ]))
        connected.show(.connected(tools: 0))
        progress.children.append(ConnectorSetupParts.card([
            ConnectorSetupParts.line([ring, step]), code, problem, connected.view
        ]))
    }

    private var limitsText: String {
        L10n.format("Connect local apps, that computer's own data, mail passwords, and App Store Connect keys on %@.", model.name)
    }

    private func draw(_ shape: Shape) {
        guard shape != drawn else { return }
        drawn = shape
        fields = []
        choice = nil
        guard shape.service != nil else {
            drawServices()
            let limits = SettingsGroup.text(limitsText)
            self.limits = limits
            page.child = ConnectorSetupParts.column(spacing: 10, [searchRow, services, limits])
            return
        }
        limits = nil
        let hadKeyboard = KeptKeyboard(in: page) != nil
        let form = ConnectorSetupParts.column(spacing: 12, setup(isKept: shape.isKept))
        if fields.isEmpty {
            choice?.loaded.addHandler { sender, _ in if let choice = sender as? Button { WindowKeyboard.give(to: choice) } }
        }
        page.child = form
        guard hadKeyboard, fields.isEmpty, choice == nil else { return }
        page.leaveOutQuickPress()
        KeyboardRest.take(in: page)
    }

    private func drawServices() {
        services.children.clear()
        for preset in RemoteConnectorForm.presets(matching: search.text) {
            services.children.append(service(preset.id, name: preset.name, detail: RemoteConnectorForm.method(for: preset),
                                             icon: ConnectorIcon.element(preset.name, presetID: preset.id)))
        }
        let name = L10n.string("Custom connector")
        services.children.append(service(RemoteConnectorForm.customID, name: name,
                                         detail: L10n.string("A remote MCP server (Streamable HTTP)"),
                                         icon: ConnectorIcon.element(name)))
    }

    private func service(_ id: String, name: String, detail: String, icon: Border) -> UIElement {
        let open = SettingsGroup.button(L10n.string("Set up…")) { [weak self] in self?.choose(id) }
        try? AutomationProperties.setName(open, "\(name), \(L10n.string("Set up…"))")
        let row = ConnectorIcon.leading(icon, SettingsGroup.row(title: name, description: detail, control: open).row)
        row.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        return row
    }

    private func setup(isKept: Bool) -> [UIElement] {
        var parts: [UIElement] = []
        if form.mayOpenBrowser {
            parts.append(SettingsGroup.text(
                L10n.string("Sign-in opens in this computer's browser. Return here when it finishes.")))
        }
        if isKept {
            parts.append(SettingsGroup.text(
                L10n.string("Enter corrected credentials, or leave them blank to retry the saved sign-in.")))
        }
        if form.isCustom, !isKept {
            parts.append(field(L10n.string("Name"), \.name, placeholder: L10n.string("Connector name")))
            parts.append(field(L10n.string("Server URL"), \.address, placeholder: "https://example.com/mcp"))
        }
        if form.choosesAuthentication { parts.append(authentication(isKept: isKept)) }
        if form.showsToken { parts += token(isKept: isKept) }
        if form.preset?.id == "github", form.auth == .automatic, !isKept {
            parts.append(SettingsGroup.text(L10n.string(
                "Uses the host's GitHub app, if configured. Otherwise, choose an access token or your own OAuth client.")))
        }
        if form.showsClient { parts += oauthClient(isKept: isKept) }
        if let url = form.preset?.setupURL {
            parts.append(ConnectorSetupParts.link(L10n.string("Open service setup"), url: url))
        }
        return parts
    }

    private func authentication(isKept: Bool) -> UIElement {
        let title = L10n.string("Authentication")
        let choice = SettingsGroup.picker(named: title, options: [
            (RemoteConnectorForm.Authentication.automatic.rawValue,
             L10n.string(isKept ? "Use saved sign-in" : "Automatic sign-in")),
            (RemoteConnectorForm.Authentication.token.rawValue, L10n.string("Access token")),
            (RemoteConnectorForm.Authentication.client.rawValue, L10n.string("OAuth client"))
        ], selected: form.auth.rawValue) { [weak self] value in
            guard let self, let auth = RemoteConnectorForm.Authentication(rawValue: value) else { return }
            self.form.auth = auth
            self.follow()
        }
        self.choice = choice
        return SettingsGroup.row(title: title, control: choice).row
    }

    private func token(isKept: Bool) -> [UIElement] {
        let token = field(L10n.string("Access token"), \.token, isSecret: true)
        guard form.isCustom else { return [token] }
        return [token, field(L10n.string("Token header (optional)"), \.tokenHeader, placeholder: "Authorization"),
                SettingsGroup.text(L10n.string(isKept ? "Leave blank to keep the saved token header."
                    : "Leave blank to send the token as Authorization: Bearer."))]
    }

    private func oauthClient(isKept: Bool) -> [UIElement] {
        var parts: [UIElement] = []
        if form.offersPersonalMode { parts.append(GoogleClientEntry.personalMode()) }
        if form.isAccount, !isKept {
            parts.append(SettingsGroup.text(
                L10n.string("Leave the app fields blank to use the OAuth app already configured on the host.")))
        }
        parts.append(field(L10n.string("Client ID"), \.clientID))
        parts.append(form.asksForTenant
            ? field(L10n.string("Directory (tenant) ID"), \.tenant, placeholder: "common")
            : field(L10n.string("Client secret (optional)"), \.clientSecret, isSecret: true))
        if !form.isAccount {
            parts.append(SettingsGroup.text(L10n.string("Register this redirect URL with your OAuth app:")))
            parts.append(ConnectorSetupParts.code("http://127.0.0.1:\(ConnectorOAuth.registeredClientRedirectPort)/callback"))
        }
        return parts
    }

    private func field(_ title: String, _ value: WritableKeyPath<RemoteConnectorForm, String>, isSecret: Bool = false,
                       placeholder: String = "") -> UIElement {
        let field = ConnectorField(title, isSecret: isSecret, placeholder: placeholder, label: .above)
        field.text = form[keyPath: value]
        field.onChange = { [weak self, weak field] in
            guard let self, let field else { return }
            self.form[keyPath: value] = field.text
            self.dialog.isPrimaryButtonEnabled = self.canConnect
        }
        if fields.isEmpty { field.focusWhenShown() }
        fields.append(field)
        return field.view
    }

    private func confirms(_ confirmation: ConnectorSignInConfirmation) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                self.reply(false)
                guard !Task.isCancelled else { return reply.resume(returning: false) }
                answer = (id, reply)
                ask(confirmation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.reply(false, to: id) }
        }
    }

    private func ask(_ confirmation: ConnectorSignInConfirmation) {
        let cancel = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.reply(false) }
        question.children.append(ConnectorSetupParts.card([
            SettingsGroup.text(confirmation.title, isTitle: true),
            SettingsGroup.text(confirmation.message),
            ConnectorSetupParts.ending(StackPanel(), [
                cancel, SettingsGroup.button(L10n.string("Continue")) { [weak self] in self?.reply(true) }
            ])
        ]))
        ScreenReader.say("\(confirmation.title)\n\(confirmation.message)", from: question)
        if stage.focusState != .unfocused {
            try? question.updateLayout()
            WindowKeyboard.give(to: cancel)
        }
        log.write("host connector setup: asks about \(QAEventLog.masked(confirmation.signInHost))")
    }

    private func reply(_ isAllowed: Bool, to id: UUID? = nil) {
        guard let answer, id == nil || id == answer.id else { return }
        self.answer = nil
        let hasKeyboard = KeptKeyboard(in: question) != nil
        question.children.clear()
        if hasKeyboard { WindowKeyboard.give(to: stage) }
        answer.reply.resume(returning: isAllowed)
    }
}
