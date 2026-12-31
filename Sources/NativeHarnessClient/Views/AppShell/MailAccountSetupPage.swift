import AppKit
import SwiftUI

struct MailAccountSetupPage: View {
    let center: ConnectorCenter
    @State private var draft: MailAccountDraft
    @State private var busy = false
    @State private var error: String?
    @FocusState private var isAddressFocused: Bool
    @AppStorage(ConnectorSetupProgress.key) private var openedSteps = ""

    init(center: ConnectorCenter, address: String = "", password: String = "", preset: String? = nil) {
        self.center = center
        _draft = State(initialValue: MailAccountDraft(address: address, password: password, chosenPreset: preset))
    }

    private var preset: MailServerPreset? { draft.preset }

    private var accounts: [ConnectorRecord] { center.connectors.filter { $0.localService == .imapMail } }

    private var canConnect: Bool { draft.isComplete && !busy }

    var body: some View {
        let assistant = draft.assistant(opened: ConnectorSetupProgress.decode(openedSteps))
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(MailAccountWords.intro)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(ParityTheme.accent)
            }
            if !accounts.isEmpty { accountList }
            serviceRow
            if let service = draft.serviceOfItsOwn {
                Text(MailAccountWords.serviceOfItsOwn(service))
                    .font(.caption)
                    .foregroundStyle(.warningTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if preset?.id == "gmail" {
                Text(MailAccountWords.gmail)
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ConnectorSetupHeader(title: accounts.isEmpty ? L10n.string("Set up a mail account") : L10n.string("Add another mail account"),
                                 assistant: assistant)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(assistant.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 { Divider().padding(.leading, 28) }
                    ConnectorSetupStepRow(number: index + 1, step: step, isCurrent: assistant.current == step.id,
                                          onToggle: ConnectorSetupAssistant.mailServiceSteps.contains(step.id) ? { toggle(step.id) } : nil,
                                          onOpen: { mark(step.id) }) {
                        switch step.id {
                        case .mailAccount: accountFields
                        case .mailConnect: connectRow
                        default: EmptyView()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .parityCard(cornerRadius: 10)
            Text(MailAccountWords.removing)
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: draft.presetID) { forgetServiceSteps() }
    }

    private var serviceRow: some View {
        HStack(spacing: 8) {
            Text(L10n.string("Mail service")).font(.callout.weight(.medium))
            Spacer(minLength: 6)
            Picker(L10n.string("Mail service"), selection: Binding(get: { draft.presetID }, set: { draft.chosenPreset = $0 })) {
                if draft.presetID == nil { Text(L10n.string("Choose a service")).tag(String?.none) }
                ForEach(MailServerPreset.all) { preset in
                    Text(L10n.string(preset.name)).tag(Optional(preset.id))
                }
                Divider()
                Text(L10n.string("Other IMAP server")).tag(Optional(MailAccountDraft.otherID))
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var accountFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(L10n.string("Email address"), text: $draft.address, prompt: "name@example.com", focus: $isAddressFocused)
                .modalInitialFocus($isAddressFocused)
            MailAppPasswordField(url: preset?.appPasswordURL(for: draft.trimmedAddress), onOpen: markAppPasswordStep) {
                SecureField("", text: $draft.password)
            }
            if let preset, preset.id == "gmail" {
                Text(verbatim: MailAccountWords.servers(of: preset))
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
            }
            if draft.isOther { serverFields }
        }
        .font(.callout)
        .padding(.top, 2)
    }

    private var serverFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(L10n.string("IMAP server"), text: $draft.custom.imapHost, prompt: "imap.example.com")
            portRow(L10n.string("IMAP port"), port: $draft.custom.imapPort, security: $draft.custom.imapSecurity)
            field(L10n.string("SMTP server"), text: $draft.custom.smtpHost, prompt: "smtp.example.com")
            portRow(L10n.string("SMTP port"), port: $draft.custom.smtpPort, security: $draft.custom.smtpSecurity)
            field(L10n.string("User name"), text: $draft.custom.imapUsername, prompt: L10n.string("The address, unless the service says otherwise"))
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String,
                       focus: FocusState<Bool>.Binding? = nil) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondaryText).frame(width: 110, alignment: .leading)
            let field = TextField("", text: text, prompt: Text(prompt).designPrompt)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityLabel(label)
            if let focus { field.focused(focus) } else { field }
        }
    }

    private func portRow(_ label: String, port: Binding<Int>, security: Binding<MailSocketSecurity>) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondaryText).frame(width: 110, alignment: .leading)
            TextField("", value: port, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .accessibilityLabel(label)
            Picker(label, selection: security) {
                Text("TLS").tag(MailSocketSecurity.tls)
                Text("STARTTLS").tag(MailSocketSecurity.startTLS)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var connectRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    connect()
                } label: {
                    if busy { ProgressView().controlSize(.small) } else { Text(L10n.string("Connect")) }
                }
                .parityProminentButton()
                .modalConfirm()
                .disabled(!canConnect)
                Spacer(minLength: 0)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.badTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private var accountList: some View {
        VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Divider().padding(.leading, 12) }
                let state = ConnectorSettingsState.make(record, in: center)
                HStack(spacing: 8) {
                    Text(record.account ?? record.name).font(.callout.weight(.medium))
                    if record.displayName != record.name {
                        Text(record.name).font(.caption).foregroundStyle(.secondaryText)
                    }
                    Circle().fill(state.color).frame(width: 7, height: 7)
                    Text(state.word).font(.caption.weight(.medium)).foregroundStyle(.secondaryText)
                    if case .error(let reason) = state {
                        Text(reason).font(.caption).foregroundStyle(.badTint).lineLimit(2).help(reason)
                    }
                    Spacer(minLength: 6)
                    ConnectorManageButtons(center: center, record: record)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 12)
        .parityCard(cornerRadius: 10)
    }

    private func connect() {
        guard canConnect else { return }
        busy = true
        error = nil
        let entered = draft
        Task {
            do {
                try await entered.connect(in: center)
                draft.clear(entered)
                forgetServiceSteps()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func forgetServiceSteps() {
        openedSteps = ConnectorSetupProgress.withoutMailSteps(openedSteps)
    }

    private func markAppPasswordStep() {
        if let step = draft.appPasswordStep { mark(step) }
    }

    private func mark(_ step: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.marked(step, in: openedSteps)
    }

    private func toggle(_ step: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.toggled(step, in: openedSteps)
    }
}

struct MailAppPasswordField<Field: View>: View {
    let url: URL?
    var onOpen: () -> Void = {}
    @ViewBuilder var field: () -> Field

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(L10n.string("App password"))
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                field()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.string("App password"))
                if let url {
                    Button {
                        if OutsideBrowser.open(url) { onOpen() }
                    } label: {
                        Label(L10n.string("Create app password"), systemImage: "arrow.up.right")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}
