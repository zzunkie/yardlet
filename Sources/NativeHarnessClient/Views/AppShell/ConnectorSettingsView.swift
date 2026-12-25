import AppKit
import SwiftUI

struct ConnectorSettingsView: View {
    let center: ConnectorCenter
    var isRemote = false
    var canEditSettings = true
    var remoteNote: String? = nil
    var claudeAIConnectorsOverride: Binding<Bool>? = nil
    var onRemoteAdd: (() -> Void)? = nil
    var onRemoteConnect: ((ConnectorRecord) -> Void)? = nil
    @State private var adding: ConnectorAddSheet.Start?
    @AppStorage(ClaudeAIConnectorPreference.key) private var claudeAIConnectors = false
    @AppStorage(Self.importDismissedKey) private var importDismissed = false

    static let importDismissedKey = "YardletConnectorImportDismissed"

    var body: some View {
        let records = ConnectorSettingsState.ordered(center)
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.string("Tools of the services you connect here work in every task, whichever harness or account it uses."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let remoteNote {
                    Text(remoteNote)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if center.cannotReadSavedSettings {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(L10n.format("Yardlet couldn't read %@, so your saved connectors aren't shown. The file is left as it is, and changes made here are lost when Yardlet quits.",
                                     "~/\(YardletProduct.storageDirectoryName)/connectors.json"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }

            VStack(alignment: .leading, spacing: ParitySpace.s8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.string("Your connectors"))
                        .font(.headline)
                        .settingsAnchor(SettingsSearch.Anchor.addConnector)
                    Spacer(minLength: 8)
                    if (!isRemote || onRemoteAdd != nil), !records.isEmpty {
                        Button {
                            addConnector()
                        } label: {
                            Label(L10n.string("Add connector"), systemImage: "plus")
                        }
                        .controlSize(.small)
                        .disabled(!canEditSettings)
                    }
                }
                .frame(minHeight: 22)
                if records.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                            if index > 0 { Divider().padding(.leading, 42) }
                            ConnectorRow(
                                center: center,
                                record: record,
                                isRemote: isRemote,
                                canEditSettings: canEditSettings,
                                onSetUp: { adding = .preset($0) },
                                onRemoteConnect: onRemoteConnect
                            )
                        }
                    }
                    .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
                    .parityCard()
                    Text(L10n.string("Claude Code tasks get changes from their next turn, and other tasks when they next start or resume."))
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
                }
            }

            if !isRemote {
                let suggestions = center.importSuggestions
                if !importDismissed, !suggestions.isEmpty {
                    ConnectorImportList(suggestions: suggestions, center: center,
                                        onSetUp: { preset in adding = .preset(preset) },
                                        onReview: { draft in adding = .program(draft) },
                                        onDismiss: { importDismissed = true })
                }

                ConnectorSetupTiles(center: center) { preset in adding = .preset(preset) }
            }

            VStack(spacing: 0) {
                claudeAIRow
            }
            .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
            .parityCard()
        }
        .task {
            guard !isRemote else { return }
            await center.loadNativeInventory()
        }
        .sheet(item: $adding) { start in
            ConnectorAddSheet(center: center, start: start) { adding = nil }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "powerplug")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.secondary)
            Text(L10n.string("No connectors yet"))
                .font(SettingsMetrics.groupTitleFont)
            if !isRemote || onRemoteAdd != nil {
                Button(L10n.string("Add connector"), action: addConnector)
                    .parityProminentButton()
                    .controlSize(.small)
                    .padding(.top, 2)
                    .disabled(!canEditSettings)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ParitySpace.s24)
        .padding(.horizontal, ParitySpace.s16)
        .parityCard()
    }

    private func addConnector() {
        if isRemote { onRemoteAdd?() } else { adding = .directory }
    }

    private var claudeAIRow: some View {
        SettingsRow(setting: .claudeAIConnectors) {
            Toggle(YardletSetting.claudeAIConnectors.title, isOn: claudeAIConnectorsOverride ?? $claudeAIConnectors)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!canEditSettings)
        }
    }
}

struct ConnectorSetupTiles: View {
    let center: ConnectorCenter
    let onOpen: (ConnectorPreset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Set up in one go")).font(.headline)
            Text(L10n.string("For services that need an app of your own."))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                tile(name: "Google", detail: L10n.string("Gmail · Calendar · Drive"), status: googleStatus,
                     done: googleConnected > 0, preset: "gmail")
                Divider().padding(.leading, 42)
                tile(name: "Microsoft 365", detail: L10n.string("Outlook · OneDrive · Teams"), status: microsoftStatus,
                     done: center.canSignInWithMicrosoft && microsoftConnected > 0, preset: "outlook-mail")
                Divider().padding(.leading, 42)
                tile(name: "Slack", detail: L10n.string("From Yardlet's manifest"), status: slackStatus,
                     done: slack?.status == .connected, preset: "slack")
                Divider().padding(.leading, 42)
                tile(name: "Zoom", detail: L10n.string("Meetings · Chat · Docs"), status: zoomStatus,
                     done: zoom.contains { $0.status == .connected }, preset: "zoom-meetings")
            }
            .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
            .parityCard()
            .padding(.top, 2)
        }
    }

    private var googleConnected: Int {
        center.googleAccounts.filter { $0.services.contains { $0.status == .connected } }.count
    }

    private var googleStatus: String {
        let count = center.googleAccounts.count
        guard count == 0 else { return L10n.format("%lld Google accounts", Int64(count)) }
        return center.googleAppClientID == nil ? L10n.string("Not set up") : L10n.string("App saved · no account yet")
    }

    private var microsoftConnected: Int {
        center.microsoftAccounts.filter { $0.services.contains { $0.status == .connected } }.count
    }

    private var microsoftStatus: String {
        guard center.canSignInWithMicrosoft else { return L10n.string("Not set up") }
        let count = center.microsoftAccounts.count
        guard count == 0 else { return L10n.format("%lld Microsoft accounts", Int64(count)) }
        return center.microsoftApp == nil ? L10n.string("Sign in to start") : L10n.string("App saved · no account yet")
    }

    private var zoom: [ConnectorRecord] {
        center.connectors.filter { $0.preset?.isZoom == true }
    }

    private var zoomStatus: String {
        zoom.isEmpty ? L10n.string("Not set up") : L10n.format("%lld products added", Int64(zoom.count))
    }

    private var slack: ConnectorRecord? {
        center.connectors.first { $0.presetID == "slack" && $0.preset != nil }
    }

    private var slackStatus: String {
        guard let slack else { return L10n.string("Not set up") }
        return ConnectorSettingsState.make(slack, in: center).word
    }

    private func tile(name: String, detail: String, status: String, done: Bool, preset id: String) -> some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            ConnectorIcon(name: name, presetID: id == "gmail" ? nil : id, sources: id == "gmail" ? .google : nil, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(SettingsMetrics.titleFont)
                Text(detail).font(SettingsMetrics.detailFont).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(done ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                Text(status).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            .fixedSize()
            Button(done ? L10n.string("Open") : L10n.string("Set up…")) {
                if let preset = ConnectorPreset.preset(id: id) { onOpen(preset) }
            }
            .controlSize(.small)
        }
        .padding(.vertical, ParitySpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsAnchor(SettingsSearch.Anchor.setUp(id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.format("Set up %@", name))
        .accessibilityValue(status)
    }
}

extension ConnectorSettingsState {
    var color: Color {
        switch self {
        case .connected: .green
        case .connecting, .waitingForBrowser: ParityTheme.accent
        case .needsSignIn: .orange
        case .error: .red
        case .notConnected: .secondary
        }
    }
}

struct RedirectURIField: View {
    var body: some View {
        HStack(spacing: 6) {
            Text(L10n.string("Redirect URL"))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondary)
            Text(ConnectorOAuth.registeredClientRedirectURI.absoluteString)
                .font(SettingsMetrics.detailFont.monospaced()).fontDesign(nil)
                .textSelection(.enabled)
            Button {
                TranscriptClipboard.copy(ConnectorOAuth.registeredClientRedirectURI.absoluteString)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Copy"))
            .accessibilityLabel(L10n.string("Copy redirect URL"))
        }
    }
}

private struct ConnectorRow: View {
    let center: ConnectorCenter
    let record: ConnectorRecord
    var isRemote = false
    var canEditSettings = true
    var onSetUp: (ConnectorPreset) -> Void = { _ in }
    var onRemoteConnect: ((ConnectorRecord) -> Void)? = nil
    @State private var entering: Entry?
    @State private var token = ""
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var confirmsRemoval = false

    private typealias Entry = ConnectorSettingsProjection.Entry

    private var state: ConnectorSettingsState { .make(record, in: center) }

    var body: some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            ConnectorIcon(name: record.name, presetID: record.presetID, sources: record.iconSources, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.name).font(SettingsMetrics.titleFont)
                if let detail {
                    Text(detail)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if case let .error(reason) = state {
                    Text(reason)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else if let note = ConnectorSettingsState.note(record, in: center) {
                    Text(note)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(note)
                }
                if state == .waitingForBrowser, let code = center.deviceCodes[record.id] {
                    gitHubCode(code)
                }
                switch entering {
                case .token?: tokenEntry
                case .client?: clientEntry
                case nil: EmptyView()
                }
            }
            Spacer(minLength: 8)
            statusLabel
            if ConnectorSettingsProjection.showsSwitch(record, in: center) {
                Toggle(record.name, isOn: Binding(
                    get: { center.isOn(record.id) },
                    set: { center.setConnector(record.id, on: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!canEditSettings)
            }
            if !isRemote {
                primaryAction
                moreMenu
            } else {
                if let onRemoteConnect, record.status != .connected, ConnectorSettingsProjection.signsInRemotely(record) {
                    Button(L10n.string("Reconnect")) { onRemoteConnect(record) }
                        .controlSize(.small)
                        .disabled(!canEditSettings || center.activity[record.id] != nil)
                }
                if !menuItems.isEmpty { moreMenu.disabled(!canEditSettings) }
            }
        }
        .padding(.vertical, ParitySpace.s12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(record.displayName)
    }

    private func gitHubCode(_ code: String) -> some View {
        HStack(spacing: 6) {
            Text(L10n.string("Paste this code on GitHub's page:"))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondary)
            Text(code)
                .font(.callout.monospaced().weight(.semibold)).fontDesign(nil)
                .textSelection(.enabled)
            Button {
                TranscriptClipboard.copy(code)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Copy"))
            .accessibilityLabel(L10n.string("Copy the GitHub code"))
        }
        .padding(.top, 2)
    }

    private var detail: String? { ConnectorSettingsProjection.detail(record, in: center) }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            switch state {
            case .connecting, .waitingForBrowser:
                ProgressView().controlSize(.mini)
            default:
                Circle().fill(state.color).frame(width: 7, height: 7)
            }
            Text(state.word)
                .font(.caption.weight(.medium))
                .foregroundStyle(stateTextStyle)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var stateTextStyle: AnyShapeStyle {
        switch state {
        case .needsSignIn: AnyShapeStyle(.orange)
        case .error: AnyShapeStyle(.red)
        default: AnyShapeStyle(.secondary)
        }
    }

    private var tokenEntry: some View {
        HStack(spacing: 6) {
            SecureField(record.preset?.tokenQueryParameter == nil ? L10n.string("Access token") : L10n.string("API key"),
                        text: $token)
                .textFieldStyle(.roundedBorder)
                .onSubmit(connectWithToken)
            Button(L10n.string("Cancel")) {
                entering = nil
                token = ""
            }
            Button(L10n.string("Connect"), action: connectWithToken)
                .keyboardShortcut(MacShortcut.confirmDialog.binding)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .controlSize(.small)
        .padding(.top, ParitySpace.s4)
    }

    private var clientEntry: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField(L10n.string("OAuth client ID"), text: $clientID)
                SecureField(L10n.string("Client secret (optional)"), text: $clientSecret)
            }
            .textFieldStyle(.roundedBorder)
            RedirectURIField()
            if let preset = record.preset { ConnectorGuideLinks(preset: preset) }
            HStack(spacing: 6) {
                Spacer()
                Button(L10n.string("Cancel")) {
                    entering = nil
                    clientID = ""
                    clientSecret = ""
                }
                Button(L10n.string("Sign in"), action: connectWithClient)
                    .keyboardShortcut(MacShortcut.confirmDialog.binding)
                    .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .controlSize(.small)
        .padding(.top, ParitySpace.s4)
    }

    private func connectWithToken() {
        let value = token
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        entering = nil
        token = ""
        Task { try? await center.useToken(value, for: record.id) }
    }

    private func connectWithClient() {
        let id = clientID
        let secret = clientSecret
        entering = nil
        clientID = ""
        clientSecret = ""
        Task { try? await center.useRegisteredClient(id: id, secret: secret, for: record.id) }
    }

    @ViewBuilder
    private var primaryAction: some View {
        switch state {
        case .connecting, .waitingForBrowser:
            Button(L10n.string("Cancel")) { center.cancelConnect(record.id) }
                .controlSize(.small)
        case .connected:
            EmptyView()
        case .needsSignIn, .error, .notConnected:
            if entering == nil {
                Button(ConnectorSettingsProjection.actionTitle(record, in: center), action: signIn)
                    .controlSize(.small)
            }
        }
    }

    private func signIn() {
        switch ConnectorSettingsProjection.signIn(record, in: center) {
        case .setUp: if let preset = record.preset { onSetUp(preset) }
        case let .enter(entry): entering = entry
        case .reconnect: center.reconnect(record.id)
        case .connect: center.connect(record.id)
        }
    }

    private var menuItems: [ConnectorSettingsProjection.MenuItem] {
        isRemote ? ConnectorSettingsProjection.remoteMenu(record, in: center, canReconnect: onRemoteConnect != nil)
            : ConnectorSettingsProjection.menu(record, in: center)
    }

    private var moreMenu: some View {
        Menu {
            ForEach(Array(menuItems.enumerated()), id: \.offset) { index, item in
                if item == .remove, index > 0 { Divider() }
                menuButton(item)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.format("More for %@", record.displayName))
        .confirmsConnectorRemoval(record, in: center, isPresented: $confirmsRemoval)
    }

    @ViewBuilder
    private func menuButton(_ item: ConnectorSettingsProjection.MenuItem) -> some View {
        switch item {
        case .reloadTools: Button(item.title) { center.connect(record.id) }
        case .reconnect:
            Button(item.title) { if isRemote { onRemoteConnect?(record) } else { center.reconnect(record.id) } }
                .disabled(isRemote && center.activity[record.id] != nil)
        case .disconnect: Button(item.title) { center.disconnect(record.id) }
        case .accounts: Button(item.title) { if let preset = record.preset { onSetUp(preset) } }
        case let .privacySettings(kind): Button(item.title) { NSWorkspace.shared.open(kind.privacySettingsURL) }
        case .useToken: Button(item.title) { entering = .token }
        case .useClient:
            Button(item.title) {
                clientID = record.oauthClientID ?? ""
                entering = .client
            }
        case let .addMicrosoftAccount(enabled):
            Button(item.title) { center.addAccount(services: [.outlookMail, .outlookCalendar, .oneDrive]) }
                .disabled(!enabled)
        case let .setupPage(url): Button(item.title) { NSWorkspace.shared.open(url) }
        case .remove: Button(item.title, role: .destructive) { confirmsRemoval = true }
        }
    }
}

struct ConnectorImportList: View {
    let suggestions: [ConnectorImportSuggestion]
    let center: ConnectorCenter
    let onSetUp: (ConnectorPreset) -> Void
    var onReview: (ConnectorProgramDraft) -> Void = { _ in }
    let onDismiss: () -> Void
    @State private var unreadable: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
                Text(L10n.string("You use these elsewhere"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L10n.string("Hide"), action: onDismiss)
                    .buttonStyle(.borderless)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
            }
            Text(L10n.string("Found in your other apps' and harnesses' settings. Connecting one here leaves those settings as they are."))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    if index > 0 { Divider().padding(.leading, ParitySpace.s20 + 10) }
                    row(suggestion)
                }
            }
            .padding(.horizontal, 10)
            .overlay {
                RoundedRectangle(cornerRadius: 10).stroke(ParityTheme.separator)
            }
            if let unreadable {
                Text(unreadable).font(SettingsMetrics.detailFont).foregroundStyle(.red)
            }
        }
    }

    private func row(_ suggestion: ConnectorImportSuggestion) -> some View {
        HStack(spacing: 10) {
            ConnectorIcon(name: suggestion.name, presetID: presetID(suggestion), size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.name).font(.callout)
                Text(([suggestion.foundIn.joined(separator: ", ")] + programDetail(suggestion)).joined(separator: " · "))
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if case .program(let name, let server, let home) = suggestion.target {
                Button(L10n.string("Review…")) { review(name: name, server: server, home: home, place: suggestion.foundIn.first ?? "") }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
            } else {
                Button(L10n.string("Connect in Yardlet")) {
                    if suggestion.connectsInOneClick || (presetID(suggestion) == "github" && center.canSignInToGitHub) {
                        connect(suggestion)
                    } else if case .preset(let preset) = suggestion.target {
                        onSetUp(preset)
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(suggestion.name)
    }

    private func review(name: String, server: NativeMCPServer, home: NativeMCPHome, place: String) {
        unreadable = nil
        Task {
            let launch = await Task.detached { NativeMCPLaunch.read(server, in: home) }.value
            if let launch {
                onReview(.imported(name: name, place: place, launch: launch))
            } else {
                unreadable = L10n.format("%@'s settings no longer have %@.", place, name)
            }
        }
    }

    private func programDetail(_ suggestion: ConnectorImportSuggestion) -> [String] {
        guard case .program(_, let server, _) = suggestion.target, !server.detail.isEmpty else { return [] }
        return [server.detail]
    }

    private func presetID(_ suggestion: ConnectorImportSuggestion) -> String? {
        if case .preset(let preset) = suggestion.target { return preset.id }
        return nil
    }

    private func connect(_ suggestion: ConnectorImportSuggestion) {
        let preset: ConnectorPreset? = if case .preset(let preset) = suggestion.target { preset } else { nil }
        Task {
            guard let url = suggestion.serverURL,
                  let record = try? await center.add(name: suggestion.name, serverURL: url, preset: preset)
            else { return }
            center.connect(record.id)
        }
    }
}
