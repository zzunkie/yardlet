import SwiftUI

struct MailSignatureSheet: View {
    let accountID: UUID
    let address: String
    var defaults: UserDefaults = .yardlet
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(accountID: UUID, address: String, defaults: UserDefaults = .yardlet) {
        self.accountID = accountID
        self.address = address
        self.defaults = defaults
        _text = State(initialValue: MailSignaturesStore(defaults: defaults).signature(for: accountID) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            VStack(alignment: .leading, spacing: ParitySpace.s4) {
                Text(L10n.string("Mail signature"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(address)
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 110, maxHeight: 180)
                .padding(ParitySpace.s8)
                .background(ParityTheme.input, in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
                        .strokeBorder(ParityTheme.separator, lineWidth: 1)
                }
                .accessibilityLabel(L10n.string("Mail signature"))
            Text(L10n.string("Added automatically to new messages, replies, and forwards from this account. Leave blank to omit it."))
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: ParitySpace.s8) {
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(L10n.string("Clear"), role: .destructive) { text = "" }
                }
                Spacer(minLength: ParitySpace.s8)
                Button(L10n.string("Cancel")) { dismiss() }
                Button(L10n.string("Save")) {
                    MailSignaturesStore(defaults: defaults).setSignature(text, for: accountID)
                    dismiss()
                }
                .parityProminentButton()
                .modalConfirm()
            }
        }
        .padding(ParitySpace.s20)
        .frame(width: 440)
        .modalKeyboardScope { dismiss() }
    }
}
