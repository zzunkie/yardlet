import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppStoreConnectSetupPage: View {
    let center: ConnectorCenter
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    @State private var team: Bool
    @State private var keyFile: URL?
    @State private var keyID: String
    @State private var issuerID: String
    @State private var busy = false
    @State private var error: String?
    @State private var connectedFile: URL?
    @AppStorage(ConnectorSetupProgress.key) private var openedSteps = ""

    init(center: ConnectorCenter, team: Bool = true, keyFile: URL? = nil, keyID: String = "", issuerID: String = "",
         trash: ((URL) throws -> Void)? = nil) {
        self.center = center
        if let trash { self.trash = trash }
        _team = State(initialValue: team)
        _keyFile = State(initialValue: keyFile)
        _keyID = State(initialValue: keyID)
        _issuerID = State(initialValue: issuerID)
    }

    private var keys: [ConnectorRecord] { center.appStoreConnectKeys }

    private var keyIDValidation: ConnectorSetupAssistant.Validation { ConnectorSetupAssistant.validateAppStoreKeyID(keyID) }
    private var issuerValidation: ConnectorSetupAssistant.Validation { ConnectorSetupAssistant.validateIssuerID(issuerID) }

    private var canConnect: Bool {
        keyFile != nil && keyIDValidation.isValid && (!team || issuerValidation.isValid) && !busy
    }

    private var assistant: ConnectorSetupAssistant {
        .appStoreConnect(opened: ConnectorSetupProgress.decode(openedSteps),
                         keyChosen: keyFile != nil && keyIDValidation.isValid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(AppStoreConnectWords.intro)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(ParityTheme.accent)
            }
            if !keys.isEmpty { keyList }
            if let connectedFile { trashQuestion(connectedFile) }
            ConnectorSetupHeader(title: keys.isEmpty ? L10n.string("Set up App Store Connect") : L10n.string("Add another key"),
                                 assistant: assistant)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(assistant.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 { Divider().padding(.leading, 28) }
                    ConnectorSetupStepRow(number: index + 1, step: step, isCurrent: assistant.current == step.id,
                                          onToggle: step.id == .ascCreateKey ? { toggle(step.id) } : nil,
                                          onOpen: { mark(step.id) }) {
                        switch step.id {
                        case .ascKeyFile: keyFields
                        case .ascConnect: connectRow
                        default: EmptyView()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .parityCard(cornerRadius: 10)
            Text(L10n.string("Reading comes first: apps, builds, TestFlight, reviews, and App Store versions. Inviting or removing testers, giving a build to a group, answering a review, and submitting for review ask you each time."))
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trashQuestion(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(AppStoreConnectWords.trashQuestion(file.lastPathComponent))
                    .font(.callout.weight(.medium))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.successTint)
            }
            Text(AppStoreConnectWords.trashAdvice)
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 6)
                Button(L10n.string("Keep the File")) { connectedFile = nil }
                Button(AppStoreConnectWords.moveToTrash, action: moveToTrash)
                    .parityProminentButton()
            }
            .controlSize(.small)
        }
        .padding(12)
        .parityCard(cornerRadius: 10)
    }

    private var keyList: some View {
        VStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Divider().padding(.leading, 12) }
                let state = ConnectorSettingsState.make(record, in: center)
                HStack(spacing: 8) {
                    Text(L10n.format("Key %@", record.account ?? ""))
                        .font(.callout.weight(.medium))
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

    private var keyFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L10n.string("Key type"), selection: $team) {
                Text(L10n.string("Team key")).tag(true)
                Text(L10n.string("Individual key")).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack(spacing: 8) {
                Button(keyFile == nil ? L10n.string("Choose .p8 File…") : L10n.string("Choose Another…"), action: chooseFile)
                if let keyFile {
                    Label(keyFile.lastPathComponent, systemImage: "key")
                        .font(.caption.monospaced()).fontDesign(nil)
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            ConnectorValidatedField(title: L10n.string("Key ID"), text: $keyID, validation: keyIDValidation)
            if team {
                ConnectorValidatedField(title: L10n.string("Issuer ID"), text: $issuerID, validation: issuerValidation)
            } else {
                Text(L10n.string("An individual key can't reach certificates, profiles, sales and finance, or notarization."))
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .padding(.top, 2)
    }

    private var connectRow: some View {
        HStack(spacing: 8) {
            if let error {
                Text(error).font(.caption).foregroundStyle(.badTint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button(L10n.string("Connect"), action: connect)
                    .parityProminentButton()
                    .controlSize(.small)
                    .disabled(!canConnect)
            }
        }
        .padding(.top, 2)
    }

    private func mark(_ id: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.marked(id, in: openedSteps)
    }

    private func toggle(_ id: ConnectorSetupAssistant.StepID) {
        openedSteps = ConnectorSetupProgress.toggled(id, in: openedSteps)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = L10n.string("Choose the App Store Connect key")
        panel.allowedContentTypes = [UTType(filenameExtension: "p8") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        keyFile = url
        error = nil
        if let id = AppStoreConnectKey.keyID(fromFileName: url.lastPathComponent) { keyID = id }
    }

    private func connect() {
        guard let keyFile else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await center.connectAppStoreConnect(keyFile: keyFile, keyID: keyID, issuerID: team ? issuerID : nil)
                connectedFile = keyFile
                self.keyFile = nil
                keyID = ""
                issuerID = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func moveToTrash() {
        guard let file = connectedFile else { return }
        connectedFile = nil
        do {
            try trash(file)
        } catch {
            self.error = AppStoreConnectWords.trashFailure(error.localizedDescription)
        }
    }
}
