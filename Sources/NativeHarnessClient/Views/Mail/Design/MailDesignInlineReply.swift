import SwiftUI
import UniformTypeIdentifiers

struct MailDesignInlineReply: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let thread: MailThread

    @State private var showsCc = false
    @State private var showsBcc = false
    @State private var showsFormatting = false
    @State private var isDropTargeted = false
    @State private var editorHeight: CGFloat = 112
    @State private var richController = MailRichTextController()
    @Environment(\.yardletInterfaceScale) private var scale

    private var isGoing: Bool { window.sendsAt != nil || window.isSending }

    var body: some View {
        if let composition = window.composition {
            Group {
                if window.aiDraft.isPrompting {
                    MailAIDraftCard(center: center, window: window)
                } else {
                    replyCard(composition)
                }
            }
            .onChange(of: composition.cc.isEmpty, initial: true) { _, isEmpty in
                if !isEmpty { showsCc = true }
            }
            .onChange(of: composition.bcc.isEmpty, initial: true) { _, isEmpty in
                if !isEmpty { showsCc = true; showsBcc = true }
            }
            .task(id: composition.content) {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await window.save(in: center)
            }
        }
    }

    private func replyCard(_ composition: MailComposition) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRows(composition)
            DesignRule()
            if isGoing { undoStrip.padding(.top, 8) }
            if let failure = window.writingFailure {
                Text(failure)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            MailRichTextEditor(
                compositionID: composition.id,
                syncRevision: window.aiDraft.draftRevision,
                hasAIUndo: window.aiDraft.undoSnapshot != nil,
                composition: composition,
                controller: richController,
                scale: scale,
                minHeight: 96 * scale,
                maxHeight: 240 * scale,
                onChange: { plain, html, inlineImages in
                    window.updateRichBody(plain: plain, html: html, inlineImages: inlineImages)
                },
                onAttachFiles: { window.attachFiles($0) },
                onPasteImage: { window.attachPastedImage($0) },
                onFallbackUndo: { window.undoAIDraft() },
                measuredHeight: $editorHeight
            )
            .frame(height: editorHeight)
            .padding(.vertical, 10)
            .disabled(isGoing)

            if !composition.attachments.isEmpty {
                SentAttachmentFlow(spacing: 8, alignsTrailing: false) {
                    ForEach(composition.attachments, id: \.self) { url in
                        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                        MailDesignAttachmentChip(name: url.lastPathComponent, size: size.map(Int64.init)) {
                            window.removeAttachment(url)
                        }
                    }
                }
                .padding(.bottom, 10)
                .disabled(isGoing)
            }

            MailComposeToolbar(
                center: center,
                window: window,
                composition: composition,
                controller: richController,
                showsFormatting: $showsFormatting,
                showsFromPicker: true,
                showsSendButton: true
            )
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 10)
        .padding(.bottom, 11)
        .designFloating(ParityRadius.composer)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: ParityRadius.composer, style: .continuous)
                    .strokeBorder(ParityTheme.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            MailComposeDrop.handle(providers, for: window)
        }
    }

    @ViewBuilder private func headerRows(_ composition: MailComposition) -> some View {
        MailRecipientField(
            label: L10n.string("Mail field to"),
            text: binding(\.to),
            center: center,
            labelWidth: 56,
            compact: true,
            isDisabled: isGoing
        ) {
            HStack(spacing: 6) {
                if let attribution = window.aiDraft.attribution {
                    attributionBadge(attribution)
                }
                if !showsCc {
                    Button(L10n.string("Mail field cc")) { showsCc = true }
                        .designButton(.quiet, height: 24)
                        .disabled(isGoing)
                }
                if window.isSaving {
                    Text(L10n.string("Saving…"))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                } else if composition.draftID != nil {
                    DesignIconButton(systemName: "trash", help: L10n.string("Discard message"), size: 24) {
                        window.discard(in: center)
                    }
                    .disabled(isGoing)
                }
                DesignIconButton(systemName: "xmark", help: L10n.string("Close and keep as draft"), size: 26) {
                    window.close(in: center)
                }
                .disabled(isGoing)
            }
        }
        .padding(.bottom, 4)

        if showsCc {
            MailRecipientField(
                label: L10n.string("Mail field cc"),
                text: binding(\.cc),
                center: center,
                labelWidth: 56,
                compact: true,
                isDisabled: isGoing
            ) {
                if !showsBcc {
                    Button(L10n.string("Bcc")) { showsBcc = true }
                        .designButton(.quiet, height: 24)
                        .disabled(isGoing)
                }
            }
            .padding(.bottom, 4)
        }

        if showsBcc {
            MailRecipientField(
                label: L10n.string("Mail field bcc"),
                text: binding(\.bcc),
                center: center,
                labelWidth: 56,
                compact: true,
                isDisabled: isGoing
            )
            .padding(.bottom, 4)
        }
    }

    private func attributionBadge(_ attribution: MailAIDraftAttribution) -> some View {
        let descriptor = HarnessCatalog.descriptor(for: HarnessKind(rawValue: attribution.harnessID))
        return HStack(spacing: 5) {
            if let descriptor {
                HarnessLogoView(descriptor: descriptor, size: 13 * scale)
            }
            Text(L10n.format("Drafted by %@", attribution.name))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
        }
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
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(minHeight: 38 * scale)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
    }

    private func binding(_ path: WritableKeyPath<MailComposition, String>) -> Binding<String> {
        Binding(get: { window.composition?[keyPath: path] ?? "" },
                set: { window.composition?[keyPath: path] = $0 })
    }
}

enum MailComposeDrop {
    static func handle(_ providers: [NSItemProvider], for window: MailWindowState) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        for provider in matching {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = if let direct = item as? URL {
                    direct
                } else if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else if let path = item as? String {
                    URL(string: path)
                } else {
                    nil
                }
                guard let url, url.isFileURL else { return }
                Task { @MainActor in window.attachFiles([url]) }
            }
        }
        return true
    }
}
