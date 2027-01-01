import AppKit
import SwiftUI

struct SlackSetupPage: View {
    let center: ConnectorCenter
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var showsSecret = false
    @State private var busy = false
    @State private var error: String?
    @AppStorage(ConnectorSetupProgress.key) private var openedSteps = ""

    init(center: ConnectorCenter, clientID: String = "") {
        self.center = center
        _clientID = State(initialValue: clientID)
    }

    private var slack: ConnectorRecord? { center.slackConnector }

    private var idValidation: ConnectorSetupAssistant.Validation { ConnectorSetupAssistant.validateSlackClientID(clientID) }
    private var secretValidation: ConnectorSetupAssistant.Validation { ConnectorSetupAssistant.validateSlackSecret(clientSecret) }

    private var assistant: ConnectorSetupAssistant {
        .slack(opened: ConnectorSetupProgress.decode(openedSteps),
               clientEntered: idValidation.isValid || slack?.usesRegisteredClient == true,
               connected: slack?.status == .connected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(L10n.string("Yardlet uses Slack's own MCP server with a Slack app of yours. Yardlet's manifest makes the app: you pick a workspace and press Create, then paste one value here."))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(ParityTheme.accent)
            }
            ConnectorSetupHeader(title: L10n.string("Set up Slack"), assistant: assistant)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(assistant.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 { Divider().padding(.leading, 28) }
                    ConnectorSetupStepRow(number: index + 1, step: step, isCurrent: assistant.current == step.id,
                                          onToggle: step.id == .slackCreate ? { toggle(step.id) } : nil,
                                          onOpen: { mark(step.id) }) {
                        switch step.id {
                        case .slackCredentials: credentials
                        case .slackSignIn: signIn
                        default: EmptyView()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .parityCard(cornerRadius: 10)
            Text(L10n.string("Slack lets Yardlet's app stay signed in while it is used; after 30 days without use, sign in again. Only apps made in your workspace, or listed in Slack's Marketplace, can use Slack's MCP server."))
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func mark(_ id: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.marked(id, in: openedSteps)
    }

    private func toggle(_ id: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.toggled(id, in: openedSteps)
    }

    @ViewBuilder
    private var credentials: some View {
        if let slack, slack.usesRegisteredClient, clientID.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.successTint)
                Text(slack.oauthClientID ?? "")
                    .font(.caption.monospaced()).fontDesign(nil)
                    .foregroundStyle(.secondaryText)
                    .textSelection(.enabled)
                Spacer(minLength: 6)
                Button(L10n.string("Change…")) { clientID = slack.oauthClientID ?? "" }
                    .controlSize(.small)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ConnectorValidatedField(title: L10n.string("Slack client ID"), text: $clientID, validation: idValidation)
                DisclosureGroup(isExpanded: $showsSecret) {
                    ConnectorValidatedField(title: L10n.string("Client secret"), text: $clientSecret, secure: true,
                                            validation: secretValidation)
                        .padding(.top, 4)
                } label: {
                    Text(L10n.string("An app without PKCE also needs its client secret"))
                        .font(.caption)
                        .foregroundStyle(.secondaryText)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var signIn: some View {
        HStack(spacing: 8) {
            if let slack {
                let state = ConnectorSettingsState.make(slack, in: center)
                Circle().fill(state.color).frame(width: 7, height: 7)
                Text(state.word).font(.caption.weight(.medium)).foregroundStyle(.secondaryText)
                if case .connected(let tools) = state {
                    Text(L10n.format("%lld tools", Int64(tools))).font(.caption).foregroundStyle(.secondaryText)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.badTint).fixedSize(horizontal: false, vertical: true)
            }
            if let slack, case .error(let reason) = ConnectorSettingsState.make(slack, in: center) {
                Text(reason).font(.caption).foregroundStyle(.badTint).lineLimit(2)
            } else if let slack, let note = ConnectorSettingsState.note(slack, in: center) {
                Text(note).font(.caption).foregroundStyle(.secondaryText).lineLimit(1).help(note)
            }
            Spacer(minLength: 6)
            if let slack, !busy { ConnectorManageButtons(center: center, record: slack) { error = nil } }
            if busy {
                ProgressView().controlSize(.small)
            } else if slack?.status != .connected || !clientID.isEmpty {
                Button(L10n.string("Sign in to Slack"), action: signInToSlack)
                    .parityProminentButton()
                    .controlSize(.small)
                    .disabled(!canSignIn)
            }
        }
        .padding(.top, 2)
    }

    private var canSignIn: Bool {
        if !clientID.isEmpty { return idValidation.isValid && (clientSecret.isEmpty || secretValidation.isValid) }
        return slack?.usesRegisteredClient == true
    }

    private func signInToSlack() {
        busy = true
        error = nil
        Task {
            do {
                try await center.signInToSlack(clientID: clientID, secret: clientSecret)
                clientID = ""
                clientSecret = ""
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
