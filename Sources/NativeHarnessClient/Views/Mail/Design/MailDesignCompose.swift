import SwiftUI
import UniformTypeIdentifiers

struct MailDesignCompose: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    @State private var showsBcc = false
    @State private var showsFormatting = false
    @State private var isDropTargeted = false
    @State private var editorHeight: CGFloat = 260
    @State private var richController = MailRichTextController()
    @Environment(\.yardletInterfaceScale) private var scale

    private var isGoing: Bool { window.sendsAt != nil || window.isSending }

    var body: some View {
        if let composition = window.composition {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MailText.title(of: composition.kind))
                            .font(.parity(.section, scale: scale))
                            .foregroundStyle(ParityTheme.text)
                            .accessibilityAddTraits(.isHeader)
                        fromAccount(composition)
                    }
                    Spacer(minLength: 8)
                    if let attribution = window.aiDraft.attribution {
                        attributionBadge(attribution)
                    }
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
                    MailRecipientField(
                        label: L10n.string("Mail field to"),
                        text: binding(\.to),
                        center: center,
                        isDisabled: isGoing
                    )
                    DesignRule()
                    MailRecipientField(
                        label: L10n.string("Mail field cc"),
                        text: binding(\.cc),
                        center: center,
                        isDisabled: isGoing
                    ) {
                        if !showsBcc {
                            Button(L10n.string("Bcc")) { showsBcc = true }
                                .designButton(.quiet, height: 24)
                                .disabled(isGoing)
                        }
                    }
                    DesignRule()
                    if showsBcc {
                        MailRecipientField(
                            label: L10n.string("Mail field bcc"),
                            text: binding(\.bcc),
                            center: center,
                            isDisabled: isGoing
                        )
                        DesignRule()
                    }
                    field(L10n.string("Mail field subject"), text: binding(\.subject))
                    attachments(composition)
                    MailRichTextEditor(
                        compositionID: composition.id,
                        syncRevision: window.aiDraft.draftRevision,
                        hasAIUndo: window.aiDraft.undoSnapshot != nil,
                        composition: composition,
                        controller: richController,
                        scale: scale,
                        minHeight: 180 * scale,
                        maxHeight: nil,
                        onChange: { plain, html, inlineImages in
                            window.updateRichBody(plain: plain, html: html, inlineImages: inlineImages)
                        },
                        onAttachFiles: { window.attachFiles($0) },
                        onPasteImage: { window.attachPastedImage($0) },
                        onFallbackUndo: { window.undoAIDraft() },
                        measuredHeight: $editorHeight
                    )
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .disabled(isGoing)

                if window.aiDraft.isPrompting {
                    MailAIDraftCard(center: center, window: window)
                        .padding(.top, 12)
                } else {
                    DesignRule().padding(.top, 8)
                    MailComposeToolbar(
                        center: center,
                        window: window,
                        composition: composition,
                        controller: richController,
                        showsFormatting: $showsFormatting,
                        showsFromPicker: false,
                        showsSendButton: false
                    )
                    .padding(.top, 10)
                }
            }
            .frame(maxWidth: MailDesignThread.readingWidth, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, DesignMailMetrics.side)
            .padding(.top, 16)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(ParityTheme.canvas)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
                        .strokeBorder(ParityTheme.accent, lineWidth: 2)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                MailComposeDrop.handle(providers, for: window)
            }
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

    private func attributionBadge(_ attribution: MailAIDraftAttribution) -> some View {
        let descriptor = HarnessCatalog.descriptor(for: HarnessKind(rawValue: attribution.harnessID))
        return HStack(spacing: 5) {
            if let descriptor {
                HarnessLogoView(descriptor: descriptor, size: 14 * scale)
            }
            Text(L10n.format("Drafted by %@", attribution.name))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
        }
    }

    @ViewBuilder private func fromAccount(_ composition: MailComposition) -> some View {
        let address = center.account(composition.accountID)?.address ?? ""
        HStack(spacing: 6) {
            Text(L10n.string("From")).foregroundStyle(ParityTheme.text2)
            if composition.kind == .new, composition.draftID == nil, center.accounts.count > 1 {
                Menu {
                    ForEach(center.accounts) { account in
                        Button(account.address) {
                            window.switchAccount(to: account.id, in: center)
                            window.aiDraft.draftRevision += 1
                        }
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
                Button(L10n.string("Undo send")) { window.undoSend() }
                    .designButton(.secondary, height: DesignMetrics.small)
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
                                window.removeAttachment(url)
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
