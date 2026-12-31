import AppKit
import SwiftUI
import YardletRemote

struct RemoteConnectorSetupSheet: View {
    let model: RemoteHostModel
    let reconnecting: ConnectorRecord?
    let onClose: () -> Void
    @State private var client: RemoteConnectorSetupClient

    init(model: RemoteHostModel, reconnecting: ConnectorRecord?, onClose: @escaping () -> Void) {
        self.model = model
        self.reconnecting = reconnecting
        self.onClose = onClose
        _client = State(initialValue: model.makeConnectorSetupClient(userAgent: MacOAuthUserAgent()))
    }

    var body: some View {
        RemoteConnectorAddSheet(hostName: model.name, client: client, reconnecting: reconnecting, onClose: onClose)
    }
}

struct RemoteConnectorAddSheet: View {
    let hostName: String
    @Bindable var client: RemoteConnectorSetupClient
    let onClose: () -> Void
    @State private var form: RemoteConnectorForm
    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var isSearchFocused: Bool

    typealias Authentication = RemoteConnectorForm.Authentication

    init(hostName: String, client: RemoteConnectorSetupClient, reconnecting: ConnectorRecord? = nil,
         initialPresetID: String? = nil, initialAuthentication: Authentication? = nil, onClose: @escaping () -> Void) {
        self.hostName = hostName
        self.client = client
        self.onClose = onClose
        _form = State(initialValue: RemoteConnectorForm(
            reconnecting: reconnecting, presetID: initialPresetID, authentication: initialAuthentication))
    }

    private var reconnecting: ConnectorRecord? { form.reconnecting }
    private var preset: ConnectorPreset? { form.preset }
    private var existingID: String? { reconnecting?.id.uuidString ?? client.state?.connectorID }
    private var isFinished: Bool { client.state?.status == .connected }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if form.selectedID != nil, reconnecting == nil {
                    Button(action: backToDirectory) {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.string("Back"))
                    .disabled(client.isRunning)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(form.title)
                        .font(.headline)
                    Text(L10n.format("Connect a service on %@.", hostName))
                        .font(.callout)
                        .foregroundStyle(.secondaryText)
                }
                Spacer()
            }
            .padding(20)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if reconnecting == nil, form.selectedID == nil {
                            directory
                        } else {
                            setup
                        }
                        if client.isRunning || client.error != nil || isFinished {
                            progress
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modalListNavigation(directoryIDs, selection: $highlighted, proxy: proxy) { form.selectedID = $0 }
            }
            Divider()
            HStack {
                Button(L10n.string(client.isRunning ? "Cancel" : "Done"), action: close)
                Spacer()
                if form.selectedID != nil || reconnecting != nil {
                    Button(L10n.string(reconnecting == nil ? "Connect" : "Reconnect"), action: connect)
                        .parityProminentButton()
                        .disabled(!mayConnect)
                        .modalConfirm()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 580, height: 660)
        .background(ParityTheme.canvas)
        .modalKeyboardScope(back: goBack, dismiss: close)
        .onDisappear { client.cancel(); form.clearCredentials() }
    }

    private func close() {
        client.cancel()
        onClose()
    }

    private func backToDirectory() {
        form.selectedID = nil
        form.clearCredentials()
        client.reset()
        form.auth = .automatic
    }

    private func goBack() -> Bool {
        if form.selectedID != nil, reconnecting == nil, !client.isRunning {
            backToDirectory()
            return true
        }
        if form.selectedID == nil, !query.isEmpty {
            query = ""
            return true
        }
        return false
    }

    private var directoryPresets: [ConnectorPreset] { RemoteConnectorForm.presets(matching: query) }

    private var directoryIDs: [String] {
        guard reconnecting == nil, form.selectedID == nil else { return [] }
        return directoryPresets.map(\.id) + [RemoteConnectorForm.customID]
    }

    private var mayConnect: Bool { !client.isRunning && !isFinished && form.canConnect(existingID: existingID) }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField(designPrompt: L10n.string("Search services"), text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .modalInitialFocus($isSearchFocused)
                .onChange(of: query) { highlighted = nil }
            VStack(spacing: 0) {
                ForEach(directoryPresets) { preset in
                    Button {
                        form.selectedID = preset.id
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: preset.symbol)
                                .font(.title3)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.name).font(SettingsMetrics.titleFont)
                                Text(RemoteConnectorForm.method(for: preset)).font(SettingsMetrics.detailFont).foregroundStyle(.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiaryText)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 10)
                        .background(highlighted == preset.id ? ParityTheme.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .id(preset.id)
                    Divider().padding(.leading, 40)
                }
                Button {
                    form.selectedID = RemoteConnectorForm.customID
                } label: {
                    Label(L10n.string("Custom connector"), systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .background(highlighted == RemoteConnectorForm.customID ? ParityTheme.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .id(RemoteConnectorForm.customID)
            }
            Text(L10n.format("Connect local apps, Mac data, mail passwords, and App Store Connect keys on %@.", hostName))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            if form.mayOpenBrowser {
                Text(L10n.string("Sign-in opens in this computer's browser. Return here when it finishes."))
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if existingID != nil {
                detail(L10n.string("Enter corrected credentials, or leave them blank to retry the saved sign-in."))
            }
            Group {
                if form.isCustom, reconnecting == nil {
                    field(L10n.string("Name")) { TextField(designPrompt: L10n.string("Connector name"), text: $form.name) }
                        .disabled(existingID != nil)
                    field(L10n.string("Server URL")) { TextField(designPrompt: "https://example.com/mcp", text: $form.address) }
                        .disabled(existingID != nil)
                }
                if form.choosesAuthentication {
                    Picker(L10n.string("Authentication"), selection: $form.auth) {
                        Text(L10n.string(existingID == nil ? "Automatic sign-in" : "Use saved sign-in")).tag(Authentication.automatic)
                        Text(L10n.string("Access token")).tag(Authentication.token)
                        Text(L10n.string("OAuth client")).tag(Authentication.client)
                    }
                }
                if form.showsToken {
                    field(L10n.string("Access token")) { SecureField(designPrompt: L10n.string("Access token"), text: $form.token) }
                    if form.isCustom {
                        field(L10n.string("Token header (optional)")) {
                            TextField(designPrompt: "Authorization", text: $form.tokenHeader)
                        }
                        detail(existingID == nil
                            ? L10n.string("Leave blank to send the token as Authorization: Bearer.")
                            : L10n.string("Leave blank to keep the saved token header."))
                    }
                }
                if preset?.id == "github", form.auth == .automatic, existingID == nil {
                    detail(L10n.string("Uses the host's GitHub app, if configured. Otherwise, choose an access token or your own OAuth client."))
                }
                if form.showsClient {
                    if form.offersPersonalMode {
                        GooglePersonalModeLink()
                    }
                    if form.isAccount && existingID == nil {
                        detail(L10n.string("Leave the app fields blank to use the OAuth app already configured on the host."))
                    }
                    field(L10n.string("Client ID")) { TextField(designPrompt: L10n.string("Client ID"), text: $form.clientID) }
                    if !form.asksForTenant {
                        field(L10n.string("Client secret")) { SecureField(designPrompt: L10n.string("Client secret (optional)"), text: $form.clientSecret) }
                    } else {
                        field(L10n.string("Directory (tenant) ID")) { TextField(designPrompt: "common", text: $form.tenant) }
                    }
                    if !form.isAccount {
                        detail(L10n.string("Register this redirect URL with your OAuth app:"))
                        Text(verbatim: "http://127.0.0.1:\(ConnectorOAuth.registeredClientRedirectPort)/callback")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    }
                }
                if let preset, let url = preset.setupURL {
                    Link(L10n.string("Open service setup"), destination: url)
                        .font(.callout)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(client.isRunning || isFinished)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            if client.isRunning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string(client.state?.step?.kind == .callback ? "Finish signing in in your browser…" : "Connecting…"))
                }
            }
            if let code = client.deviceCode {
                Text(L10n.string("Paste this code on GitHub's page:"))
                    .font(SettingsMetrics.detailFont)
                HStack {
                    Text(code).font(.title3.monospaced()).textSelection(.enabled)
                    Button(L10n.string("Copy")) { TranscriptClipboard.copy(code) }
                }
            }
            if let error = client.error {
                Text(error).foregroundStyle(.badTint).fixedSize(horizontal: false, vertical: true)
            }
            if isFinished {
                Label(L10n.string("Connected"), systemImage: "checkmark.circle.fill").foregroundStyle(.successTint)
            }
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .parityCard()
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium))
            content()
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(SettingsMetrics.detailFont).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private func connect() {
        guard mayConnect else { return }
        let existing = existingID
        client.start(draft: form.draft(existingID: existing), connectorID: existing)
        form.clearCredentials()
    }
}
