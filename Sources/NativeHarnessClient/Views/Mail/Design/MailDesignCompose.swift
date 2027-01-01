import SwiftUI

struct MailDesignCompose: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    @State private var showsBcc = false
    @Environment(\.yardletInterfaceScale) private var scale

    private var isGoing: Bool { window.sendsAt != nil || window.isSending }

    var body: some View {
        if let composition = window.composition {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MailText.title(of: composition.kind))
                        .font(.parity(.section, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    fromAccount(composition)
                }
                .padding(.bottom, 12)
                if isGoing { undoStrip.padding(.bottom, 10) }
                if let failure = window.writingFailure {
                    Text(failure)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                }
                VStack(alignment: .leading, spacing: 0) {
                    DesignRule()
                    field(L10n.string("Mail field to"), text: binding(\.to))
                    field(L10n.string("Mail field cc"), text: binding(\.cc)) {
                        if !showsBcc {
                            Button(L10n.string("Bcc")) { showsBcc = true }.designButton(.quiet, height: 24)
                        }
                    }
                    if showsBcc { field(L10n.string("Mail field bcc"), text: binding(\.bcc)) }
                    field(L10n.string("Mail field subject"), text: binding(\.subject))
                    attachments(composition)
                    TextEditor(text: binding(\.body))
                        .font(.parity(.body, scale: scale))
                        .lineSpacing(4)
                        .foregroundStyle(ParityTheme.text)
                        .scrollContentBackground(.hidden)
                        .padding(.top, 12)
                        .padding(.horizontal, -5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(L10n.string("Message"))
                }
                .disabled(isGoing)
            }
            .frame(maxWidth: MailDesignThread.readingWidth, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, DesignMailMetrics.side)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(ParityTheme.canvas)
            .onChange(of: composition.bcc.isEmpty, initial: true) { _, isEmpty in
                if !isEmpty { showsBcc = true }
            }
            .task(id: composition.content) {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await window.save(in: center)
            }
        }
    }

    @ViewBuilder private func fromAccount(_ composition: MailComposition) -> some View {
        let address = center.account(composition.accountID)?.address ?? ""
        HStack(spacing: 6) {
            Text(L10n.string("From")).foregroundStyle(ParityTheme.text2)
            if composition.kind == .new, composition.draftID == nil, center.accounts.count > 1 {
                Menu {
                    ForEach(center.accounts) { account in
                        Button(account.address) { window.composition?.accountID = account.id }
                    }
                } label: {
                    Text(address).foregroundStyle(ParityTheme.text)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(L10n.string("From"))
                .accessibilityValue(address)
                .disabled(isGoing)
            } else {
                Text(address).foregroundStyle(ParityTheme.text)
            }
        }
        .font(.parity(.caption, scale: scale))
        .lineLimit(1)
    }

    private var undoStrip: some View {
        HStack(spacing: 10) {
            DesignSpinner(size: 12, label: L10n.string("Sending…"))
            Text(L10n.string("Sending…"))
                .font(.parity(.control, scale: scale))
                .foregroundStyle(ParityTheme.text)
            Spacer(minLength: 8)
            if window.sendsAt != nil {
                Button(L10n.string("Undo send")) { window.undoSend() }.designButton(.secondary, height: DesignMetrics.small)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 44 * scale)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
    }

    private func field<Trailing: View>(_ label: String, text: Binding<String>,
                                       @ViewBuilder trailing: () -> Trailing = { EmptyView() }) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(label)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 64 * scale, alignment: .leading)
                TextField("", text: text)
                    .textFieldStyle(.plain)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .accessibilityLabel(label)
                trailing()
            }
            .frame(minHeight: 40 * scale)
            DesignRule()
        }
    }

    @ViewBuilder private func attachments(_ composition: MailComposition) -> some View {
        if !composition.attachments.isEmpty || composition.forwardedMessageID != nil {
            VStack(alignment: .leading, spacing: 8) {
                if !composition.attachments.isEmpty {
                    SentAttachmentFlow(spacing: 8, alignsTrailing: false) {
                        ForEach(composition.attachments, id: \.self) { url in
                            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                            MailDesignAttachmentChip(name: url.lastPathComponent, size: size.map(Int64.init)) {
                                window.composition?.attachments.removeAll { $0 == url }
                            }
                        }
                    }
                }
                if composition.forwardedMessageID != nil {
                    Text(L10n.string("The original's files go with it."))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            DesignRule()
        }
    }

    private func binding(_ path: WritableKeyPath<MailComposition, String>) -> Binding<String> {
        Binding(get: { window.composition?[keyPath: path] ?? "" },
                set: { window.composition?[keyPath: path] = $0 })
    }
}
