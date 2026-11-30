import SwiftUI

/// Adds a Google account whose agent tools are connected to the mailbox with a Google app password,
/// over Gmail's IMAP and SMTP servers whatever the address's domain, so a Workspace address connects
/// as a gmail.com one does (`ConnectorCenter.addMailAccount`; docs/MAILBOX.md, "Mail accounts over IMAP").
struct GoogleMailboxAppPasswordSheet: View {
    let center: ConnectorCenter
    let address: String
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var busy = false
    @State private var issue: String?
    @FocusState private var isPasswordFocused: Bool

    static let preset = MailServerPreset.preset(id: "gmail")!
    static let appPasswordsURL = URL(string: "https://myaccount.google.com/apppasswords")!

    private var normalizedPassword: String { Self.preset.normalizedPassword(password) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("Show in Mail")).font(.headline)
            Text(L10n.string("Google signs agent tools and Mail in separately. A Google app password adds this account to Mail without Google Cloud; for a Workspace account, the administrator allows 2-Step Verification and app passwords."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link(L10n.string("Open Google App Passwords"), destination: Self.appPasswordsURL)
            VStack(alignment: .leading, spacing: 8) {
                row(L10n.string("Email address")) {
                    Text(address)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                row(L10n.string("App password")) {
                    SecureField("", text: $password, prompt: Text(verbatim: "xxxx xxxx xxxx xxxx"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L10n.string("App password"))
                        .focused($isPasswordFocused)
                        .onMacShortcutSubmit(.confirmDialog, perform: connect)
                }
            }
            .font(.callout)
            if let issue {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.string("Cancel")) { dismiss() }
                Button(action: connect) {
                    if busy { ProgressView().controlSize(.small) } else { Text(L10n.string("Connect")) }
                }
                .modalConfirm()
                .disabled(normalizedPassword.isEmpty || busy)
            }
        }
        .padding(20)
        .frame(width: 440)
        .modalInitialFocus($isPasswordFocused)
        .modalKeyboardScope(isBusy: busy) { dismiss() }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            content()
        }
    }

    private func connect() {
        guard !normalizedPassword.isEmpty, !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                try await Self.add(address, password: password, to: center)
                password = ""
                dismiss()
            } catch {
                issue = MailAccountSetupPage.explanation(for: error, preset: Self.preset)
            }
        }
    }

    /// Adds the address to the mailbox over Gmail's servers, its app password without the spaces Google shows it with.
    @discardableResult
    static func add(_ address: String, password: String, to center: ConnectorCenter) async throws -> ConnectorRecord {
        try await center.addMailAccount(address: address, password: preset.normalizedPassword(password),
                                        settings: preset.settings(for: address), name: L10n.string(preset.name))
    }
}
