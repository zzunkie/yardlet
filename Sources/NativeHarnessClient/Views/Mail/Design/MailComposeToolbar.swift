import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MailComposeToolbar: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let composition: MailComposition
    let controller: MailRichTextController
    @Binding var showsFormatting: Bool
    var showsFromPicker = true
    var showsSendButton = true

    @State private var showsLinkPopover = false
    @State private var linkInput = ""
    @State private var linkError: String?
    @Environment(\.yardletInterfaceScale) private var scale

    private var isGoing: Bool { window.sendsAt != nil || window.isSending }

    var body: some View {
        HStack(spacing: 4) {
            if showsFormatting {
                formattingPill
            }
            DesignIconButton(systemName: "paperclip", help: L10n.string("Attach files…"), size: 28) {
                MailAttachmentPicker.choose(for: window)
            }
            .disabled(isGoing)

            DesignIconButton(systemName: "textformat", help: L10n.string("Formatting"), isOn: showsFormatting, size: 28) {
                showsFormatting.toggle()
            }
            .disabled(isGoing)

            if !center.availableDraftAgents().isEmpty {
                Button {
                    window.openAIDraftPrompt(in: center)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: window.aiDraft.attribution != nil ? "arrow.clockwise" : "sparkles")
                            .font(.system(size: 11 * scale, weight: .medium))
                        Text(window.aiDraft.attribution != nil
                             ? L10n.string("Rewrite draft")
                             : L10n.string("Ask an agent to draft"))
                    }
                }
                .designButton(.quiet, height: 28)
                .disabled(isGoing)
            }

            if window.aiDraft.undoSnapshot != nil {
                Button(L10n.string("Undo")) {
                    window.undoAIDraft()
                }
                .designButton(.quiet, height: 28)
                .disabled(isGoing)
            }

            Spacer(minLength: 8)

            if showsFromPicker {
                fromSelector
            }

            if showsSendButton {
                Button(L10n.string("Send")) {
                    window.send(in: center)
                }
                .designButton(.primary, height: DesignMetrics.small)
                .keyboardShortcut(MacShortcut.sendMail.binding)
                .disabled(isGoing)
            }
        }
        .onAppear {
            controller.onOpenLinkPrompt = { openLinkPrompt() }
        }
    }

    private var formattingPill: some View {
        HStack(spacing: 0) {
            formatButton("bold", help: L10n.string("Bold"), isOn: controller.isBold) {
                controller.apply(.bold)
            }
            formatButton("italic", help: L10n.string("Italic"), isOn: controller.isItalic) {
                controller.apply(.italic)
            }
            formatButton("link", help: L10n.string("Add link…"), isOn: controller.selectedLinkURL != nil) {
                openLinkPrompt()
            }
            .popover(isPresented: $showsLinkPopover, arrowEdge: .top) {
                linkPopover
            }
            formatButton("list.bullet", help: L10n.string("Bulleted list"), isOn: controller.isBulletList) {
                controller.apply(.bulletList)
            }
            formatButton("list.number", help: L10n.string("Numbered list"), isOn: controller.isNumberList) {
                controller.apply(.numberList)
            }
            formatButton("photo", help: L10n.string("Insert image…"), isOn: false) {
                chooseInlineImage()
            }
            if center.signature(for: composition.accountID) != nil {
                formatButton("signature", help: L10n.string("Toggle signature"),
                             isOn: composition.appliedSignature != nil) {
                    toggleSignature()
                }
            }
        }
        .padding(.horizontal, 2)
        .frame(height: 28 * scale)
        .background(ParityTheme.selectedFill, in: Capsule())
        .padding(.trailing, 4)
        .disabled(isGoing)
    }

    private func formatButton(_ symbol: String, help: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5 * scale, weight: isOn ? .bold : .medium))
                .foregroundStyle(isOn ? ParityTheme.accent : ParityTheme.text)
                .frame(width: 28 * scale, height: 24 * scale)
                .background(isOn ? ParityTheme.hoverFill : .clear, in: Capsule())
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var linkPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Add link"))
                .font(.parity(.control, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
            TextField(L10n.string("https://example.com or mailto:name@example.com"), text: $linkInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280 * scale)
                .onSubmit { applyLink() }
                .accessibilityLabel(L10n.string("Link URL"))
            if let linkError {
                Text(linkError)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.string("Cancel")) { showsLinkPopover = false }
                    .designButton(.quiet, height: DesignMetrics.small)
                Button(L10n.string("Insert")) { applyLink() }
                    .designButton(.primary, height: DesignMetrics.small)
            }
        }
        .padding(12)
    }

    @ViewBuilder private var fromSelector: some View {
        let address = center.account(composition.accountID)?.address ?? ""
        if composition.kind == .new, composition.draftID == nil, center.accounts.count > 1 {
            Menu {
                ForEach(center.accounts) { account in
                    Button {
                        window.switchAccount(to: account.id, in: center)
                        window.aiDraft.draftRevision += 1
                    } label: {
                        HStack {
                            Text(account.address)
                            if account.id == composition.accountID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(ParityTheme.accent)
                        .frame(width: 6, height: 6)
                    Text(address)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9 * scale, weight: .semibold))
                }
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .padding(.horizontal, 6)
                .frame(height: 26 * scale)
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .parityPointer()
            .padding(.trailing, 4)
            .accessibilityLabel(L10n.string("From"))
            .accessibilityValue(address)
            .disabled(isGoing)
        } else if !address.isEmpty {
            HStack(spacing: 5) {
                Circle()
                    .fill(ParityTheme.accent)
                    .frame(width: 6, height: 6)
                Text(address)
                    .lineLimit(1)
            }
            .font(.parity(.caption, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .padding(.trailing, 6)
        }
    }

    private func openLinkPrompt() {
        linkInput = controller.selectedLinkURL?.absoluteString ?? ""
        linkError = nil
        showsLinkPopover = true
    }

    private func applyLink() {
        guard let url = MailRichText.normalizeLinkInput(linkInput) else {
            linkError = L10n.string("Enter an http, https, or mailto link.")
            return
        }
        linkError = nil
        showsLinkPopover = false
        controller.apply(.link(url))
    }

    private func chooseInlineImage() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if let image = window.makeInlineImage(from: url) {
                controller.apply(.inlineImage(image))
            }
        }
    }

    private func toggleSignature() {
        guard var current = window.composition else { return }
        if current.appliedSignature != nil {
            current = MailSignatureFormatter.removingAppliedSignature(from: current)
        } else {
            current = MailSignatureFormatter.applying(center.signature(for: current.accountID), to: current)
        }
        window.composition = current
        window.aiDraft.draftRevision += 1
    }
}
