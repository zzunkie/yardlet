import Foundation
import UWP
import WinUI

@MainActor
protocol ConnectorServicePage: AnyObject {
    var view: StackPanel { get }
    func refresh()
    func leave()
}

extension ConnectorServicePage {
    func leave() {}
}

@MainActor
final class SlackConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 14)
    private let center: ConnectorCenter
    private let clientID = ConnectorField(L10n.string("Slack client ID")) { ConnectorSetupAssistant.validateSlackClientID($0) }
    private let secret = ConnectorField(L10n.string("Client secret"), isSecret: true) {
        ConnectorSetupAssistant.validateSlackSecret($0)
    }
    private let savedID = ConnectorSetupParts.code("")
    private let change = SettingsGroup.button(L10n.string("Change…")) {}
    private let saved: Grid
    private let entry: StackPanel
    private let added = StackPanel()
    private var row: ConnectorManageRow?
    private let work = ConnectorWork()
    private let button: Button
    private let keep = SettingsGroup.button(L10n.string("Cancel")) {}
    private var isChanging = false
    private var steps: ConnectorSetupSteps?

    init(center: ConnectorCenter) {
        self.center = center
        saved = ConnectorIcon.leading(ConnectorSetupParts.seal(), ConnectorSetupParts.ending(savedID, [change]), spacing: 6)
        savedID.verticalAlignment = .center
        let words = L10n.string("An app without PKCE also needs its client secret")
        entry = ConnectorSetupParts.column(spacing: 6, [
            clientID.view, ConnectorSetupParts.fold(SettingsGroup.text(words), name: words, isOpen: false, secret.view),
            ConnectorSetupParts.ending(StackPanel(), [keep])
        ])
        button = ConversationStyle.prominentButton(L10n.string("Sign in to Slack")) {}
        let signIn = ConnectorSetupParts.column(spacing: 6, [
            added, ConnectorSetupParts.ending(work.problem, [work.ring, button])
        ])
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up Slack"),
            contents: [.slackCredentials: ConnectorSetupParts.column([saved, entry]), .slackSignIn: signIn],
            canMark: { $0 == .slackCreate }, make: { [weak self] in self?.assistant })
        self.steps = steps
        view.children.append(ConnectorSetupParts.info(L10n.string("Yardlet uses Slack's own MCP server with a Slack app of yours. Yardlet's manifest makes the app: you pick a workspace and press Create, then paste one value here.")))
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(L10n.string("Slack lets Yardlet's app stay signed in while it is used; after 30 days without use, sign in again. Only apps made in your workspace, or listed in Slack's Marketplace, can use Slack's MCP server.")))
        change.click.addHandler { [weak self] _, _ in self?.changeClient() }
        keep.click.addHandler { [weak self] _, _ in self?.keepClient() }
        button.click.addHandler { [weak self] _, _ in self?.signIn() }
        clientID.onChange = { [weak self] in self?.refresh() }
        secret.onChange = { [weak self] in self?.refresh() }
        work.onChange = { [weak self] in self?.refresh() }
    }

    private var assistant: ConnectorSetupAssistant {
        .slack(opened: ConnectorSetupSteps.opened,
               clientEntered: clientID.isValid || center.slackConnector?.usesRegisteredClient == true,
               connected: center.slackConnector?.status == .connected)
    }

    func leave() { work.leave() }

    func refresh() {
        steps?.refresh()
        let slack = center.slackConnector
        let usesSaved = slack?.usesRegisteredClient == true && !isChanging
        savedID.text = slack?.oauthClientID ?? ""
        ConnectorSetupParts.show(saved, when: usesSaved)
        if usesSaved { ConnectorSetupParts.handOn(from: entry, to: change) }
        ConnectorSetupParts.show(entry, when: !usesSaved)
        ConnectorSetupParts.show(keep, when: isChanging && !work.isBusy)
        if slack?.id != row?.id {
            added.children.clear()
            row = slack.map { ConnectorManageRow($0, center: center) { [weak self] in self?.work.show(nil) } }
            if let row { added.children.append(row.view) }
        }
        if let slack {
            row?.show(slack, note: ConnectorSettingsState.note(slack, in: center), countsTools: true, isBusy: work.isBusy)
        }
        let isSignedIn = slack?.status == .connected && usesSaved
        ConnectorSetupParts.enable(button, !isSignedIn && (usesSaved
            || (clientID.isValid && (secret.text.isEmpty || secret.isValid))), during: work, or: usesSaved ? change : clientID.input)
        ConnectorSetupParts.show(button, when: work.isBusy || !isSignedIn)
    }

    private func changeClient() {
        isChanging = true
        clientID.text = center.slackConnector?.oauthClientID ?? ""
        refresh()
        try? view.updateLayout()
        _ = try? clientID.input.focus(.programmatic)
    }

    private func keepClient() {
        isChanging = false
        clientID.text = ""
        secret.text = ""
        work.show(nil)
        refresh()
        try? view.updateLayout()
        _ = try? change.focus(.programmatic)
    }

    private func signIn() {
        let id = isChanging || center.slackConnector?.usesRegisteredClient != true ? clientID.text : ""
        let secret = secret.text
        work.run(for: "Slack") { [weak self] in
            guard let self else { return }
            try await self.center.signInToSlack(clientID: id, secret: secret)
            self.isChanging = false
            self.clientID.clear(id)
            self.secret.clear(secret)
        }
    }
}

@MainActor
final class ZoomConnectorPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 14)
    private let center: ConnectorCenter
    private let clientID = ConnectorField(L10n.string("Zoom client ID")) { ConnectorSetupAssistant.validateZoomClientID($0) }
    private let secret = ConnectorField(L10n.string("Client secret"), isSecret: true) {
        ConnectorSetupAssistant.validateZoomSecret($0)
    }
    private let states = ConnectorSetupParts.column(spacing: 4)
    private let work = ConnectorWork()
    private let button: Button
    private var rows: [ConnectorManageRow] = []
    private var products: Set<String>
    private var steps: ConnectorSetupSteps?

    init(center: ConnectorCenter, product: ConnectorPreset) {
        self.center = center
        products = Set(ConnectorSetupAssistant.zoomPresets.map(\.id)).union([product.id])
        button = ConversationStyle.prominentButton(L10n.string("Sign in to Zoom")) {}
        let picker = StackPanel()
        picker.orientation = .horizontal
        picker.spacing = 12
        for preset in ConnectorSetupAssistant.zoomPresets {
            let name = preset.name.replacingOccurrences(of: "Zoom ", with: "")
            picker.children.append(ConnectorSetupParts.check(name, isOn: true, name: preset.name) { [weak self] isOn in
                guard let self else { return }
                if isOn { self.products.insert(preset.id) } else { self.products.remove(preset.id) }
                self.refresh()
            })
        }
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up Zoom"),
            contents: [
                .zoomScopes: picker,
                .zoomCredentials: ConnectorSetupParts.pair(clientID, secret),
                .zoomSignIn: ConnectorSetupParts.column(spacing: 6, [
                    states, ConnectorSetupParts.ending(work.problem, [work.ring, button])
                ])
            ],
            canMark: { $0 == .zoomCreate || $0 == .zoomScopes }, make: { [weak self] in self?.assistant })
        self.steps = steps
        view.children.append(ConnectorSetupParts.info(L10n.string("Yardlet uses Zoom's own MCP servers with a Zoom app of yours. One app serves Meetings, Team Chat, and Docs; Yardlet asks Zoom only to read.")))
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(L10n.string("Each Zoom product needs its license on your account. A product your plan lacks connects but its tools answer with Zoom's reason.")))
        button.click.addHandler { [weak self] _, _ in self?.signIn() }
        clientID.onChange = { [weak self] in self?.refresh() }
        secret.onChange = { [weak self] in self?.refresh() }
        work.onChange = { [weak self] in self?.refresh() }
    }

    private var picked: [ConnectorPreset] {
        ConnectorSetupAssistant.zoomPresets.filter { products.contains($0.id) }
    }

    private var assistant: ConnectorSetupAssistant {
        .zoom(opened: ConnectorSetupSteps.opened, products: picked,
              clientEntered: (clientID.isValid && secret.isValid) || center.zoomConnectors.contains(where: \.usesRegisteredClient),
              connected: center.zoomConnectors.contains { $0.status == .connected })
    }

    func leave() { work.leave() }

    func refresh() {
        steps?.refresh()
        let added = center.zoomConnectors
        if added.map(\.id) != rows.map(\.id) {
            states.children.clear()
            rows = added.map { record in
                ConnectorManageRow(record, name: record.name, center: center) { [weak self] in self?.work.show(nil) }
            }
            for row in rows { states.children.append(row.view) }
        }
        for (record, row) in zip(added, rows) { row.show(record, isBusy: work.isBusy) }
        ConnectorSetupParts.enable(button, clientID.isValid && secret.isValid && !picked.isEmpty, during: work, or: clientID.input)
    }

    private func signIn() {
        let products = picked
        let id = clientID.text
        let secret = secret.text
        work.run(for: "Zoom") { [weak self] in
            guard let self else { return }
            try await self.center.connectZoom(products, clientID: id, secret: secret)
            self.clientID.clear(id)
            self.secret.clear(secret)
        }
    }
}
