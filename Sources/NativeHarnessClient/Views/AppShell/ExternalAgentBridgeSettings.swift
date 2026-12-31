import SwiftUI
import YardletAgentTools

struct ExternalAgentBridgeSettings: View {
    let bridge: ExternalAgentBridge
    @State private var clientName = "Claude Desktop"

    var body: some View {
        SettingsGroup(title: L10n.string("External agents")) {
            SettingsRow(title: L10n.string("Let agents on this Mac use Yardlet"),
                        detail: L10n.string("Agents such as Claude Desktop, Hermes or OpenClaw can list and read your tasks through MCP. Starting a task or sending a message waits until you allow it once."),
                        anchor: SettingsSearch.Anchor.externalAgents) {
                Toggle(L10n.string("Let agents on this Mac use Yardlet"),
                       isOn: Binding(get: { bridge.isOn }, set: { bridge.setOn($0) }))
                    .labelsHidden()
                    .toggleStyle(.paritySwitch)
                    .controlSize(.small)
            }
            if bridge.isOn {
                Divider()
                SettingsRow(title: L10n.string("Agent name"),
                            detail: L10n.string("Shown on the approval card. Give each agent its own name.")) {
                    TextField(designPrompt: L10n.string("Agent name"), text: $clientName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 160)
                }
                Divider()
                let name = ExternalAgentToolCatalog.clientName(clientName)
                HStack(alignment: .center, spacing: ParitySpace.s12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("MCP command")).font(SettingsMetrics.titleFont)
                        if let name {
                            Text(bridge.command(client: name))
                                .font(.system(.caption, design: .monospaced)).fontDesign(nil)
                                .foregroundStyle(.secondaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(L10n.format("Use 1 to %lld English letters, digits, spaces or - _ . ( ).",
                                             Int64(ExternalAgentToolCatalog.maximumNameLength)))
                                .font(SettingsMetrics.detailFont)
                                .foregroundStyle(.warningTint)
                        }
                    }
                    Spacer(minLength: ParitySpace.s12)
                    Button(L10n.string("Copy command")) {
                        if let name { TranscriptClipboard.copy(bridge.command(client: name)) }
                    }
                    .disabled(name == nil)
                    Button(L10n.string("Copy JSON")) {
                        if let name { TranscriptClipboard.copy(bridge.configuration(client: name)) }
                    }
                    .disabled(name == nil)
                }
                .controlSize(.small)
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                Divider()
                SettingsRow(title: L10n.string("Access token"),
                            detail: L10n.format("Saved in %@, readable only by you. Rotate it if another app may have read it.",
                                                "~/\(YardletProduct.storageDirectoryName)/\(ExternalAgentToolCatalog.directoryName)")) {
                    Button(L10n.string("Rotate token")) { bridge.rotateToken() }
                        .controlSize(.small)
                }
            }
            if let problem = bridge.problem {
                Divider()
                Text(L10n.format("The bridge couldn't start: %@", problem))
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.warningTint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            }
        }
    }
}

struct ExternalAgentApprovalAlert: ViewModifier {
    let bridge: ExternalAgentBridge?
    @State private var shown: ExternalAgentApproval?
    @State private var nextCardAllowedAt: ContinuousClock.Instant?

    func body(content: Content) -> some View {
        let waiting = bridge?.approvals.map(\.id) ?? []
        content
            .alert(shown?.title ?? "", isPresented: Binding(get: { shown != nil }, set: { if !$0 { hide() } }),
                   presenting: shown) { approval in
                Button(L10n.string("Deny"), role: .cancel) {
                    hide()
                    bridge?.answer(approval.id, allow: false)
                }
                Button(L10n.string("Allow once")) {
                    hide()
                    bridge?.answer(approval.id, allow: true)
                }
            } message: { approval in
                Text(approval.message)
            }
            .task(id: waiting) {
                if let shown, waiting.contains(shown.id) { return }
                hide()
                guard bridge?.approvals.isEmpty == false else { return }
                if let deadline = nextCardAllowedAt, deadline > .now {
                    try? await Task.sleep(until: deadline)
                    guard !Task.isCancelled else { return }
                }
                shown = bridge?.approvals.first
            }
    }

    private func hide() {
        guard shown != nil else { return }
        shown = nil
        nextCardAllowedAt = .now + .milliseconds(600)
    }
}
