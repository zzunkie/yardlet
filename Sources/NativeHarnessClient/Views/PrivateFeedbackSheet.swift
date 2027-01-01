import SwiftUI

struct PrivateFeedbackSheet: View {
    static let width: CGFloat = 460

    @Bindable var form: PrivateFeedbackForm
    let close: () -> Void
    @FocusState private var isMessageFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(form.context.kind == .problem ? L10n.string("Send Problem Report") : L10n.string("Send Feedback"))
                .font(.headline)
            if form.state == .sent {
                sent
            } else {
                editor
            }
            footer
        }
        .padding(20)
        .frame(width: Self.width)
        .modalInitialFocus($isMessageFocused)
        .modalKeyboardScope(isBusy: form.state == .sending, dismiss: requestClose)
        .confirmationDialog(L10n.string("Discard this note?"), isPresented: $form.confirmsDiscard) {
            Button(L10n.string("Discard"), role: .destructive, action: close)
            Button(L10n.string("Keep Editing"), role: .cancel) {}
        } message: {
            Text(L10n.string("What you wrote will not be sent."))
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $form.message)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($isMessageFocused)
                    .disabled(form.state == .sending)
                    .accessibilityLabel(L10n.string("Where did you get stuck, or what bothered you?"))
                if form.message.isEmpty {
                    Text(L10n.string("Where did you get stuck, or what bothered you?"))
                        .foregroundStyle(.tertiaryText)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(6)
            .frame(height: 130)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(ParityTheme.separator) }
            if form.isTooLong {
                Text(L10n.format("Use %@ characters or fewer for your note.",
                                 form.messageLimit.formatted()))
                    .font(.caption)
                    .foregroundStyle(.badTint)
            }

            VStack(alignment: .leading, spacing: 4) {
                TextField(designPrompt: L10n.string("Email for a reply (optional)"), text: $form.email)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.emailAddress)
                    .disabled(form.state == .sending)
                    .onMacShortcutSubmit(.confirmDialog, perform: send)
                Text(L10n.string("Leave blank to send anonymously without a reply."))
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                if !form.emailIsValid {
                    Text(L10n.string("Enter an email address, or leave it empty."))
                        .font(.caption)
                        .foregroundStyle(.badTint)
                }
            }

            if let summary = form.context.errorSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.string("Include error summary"), isOn: $form.includesErrorSummary)
                        .toggleStyle(.checkbox)
                        .disabled(form.state == .sending)
                    if form.includesErrorSummary {
                        Text(verbatim: summary)
                            .font(.caption)
                            .foregroundStyle(.secondaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            included
        }
    }

    private var included: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Sent privately to the Yardlet team, with:"))
                .font(.callout)
                .foregroundStyle(.secondaryText)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(form.context.includedLines, id: \.label) { line in
                    GridRow {
                        Text(line.label).foregroundStyle(.secondaryText)
                        Text(line.value).textSelection(.enabled)
                    }
                }
            }
            .font(.caption)
            .padding(.leading, 8)
            Text(L10n.string("Conversations, file paths, accounts, logs and screenshots are not included."))
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sent: some View {
        Label(L10n.string("Feedback sent. Thank you."), systemImage: "checkmark.circle.fill")
            .foregroundStyle(.secondaryText)
            .symbolRenderingMode(.multicolor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if case let .failed(reason) = form.state {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.badTint)
                    .fixedSize(horizontal: false, vertical: true)
            } else if form.state == .sending {
                ProgressView().controlSize(.small)
                Text(L10n.string("Sending…")).font(.caption).foregroundStyle(.secondaryText)
            }
            Spacer(minLength: 8)
            if form.state == .sent {
                Button(L10n.string("Done"), action: close)
                    .modalConfirm()
            } else {
                Button(L10n.string("Cancel"), action: requestClose)
                    .disabled(form.state == .sending)
                Button(isRetry ? L10n.string("Send Again") : L10n.string("Send"), action: send)
                    .modalConfirm(.commandReturn)
                    .parityProminentButton()
                    .disabled(!form.canSend)
            }
        }
        .parityPointer()
    }

    private func requestClose() {
        if form.state == .sent || form.mayClose() { close() }
    }

    private func send() {
        if form.canSend { form.startSending() }
    }

    private var isRetry: Bool {
        if case .failed = form.state { return true }
        return false
    }
}

struct SendProblemReportLink: View {
    let surface: PrivateFeedbackContext.Surface
    var harness: HarnessKind? = nil
    let failure: PrivateFeedbackContext.Failure
    let message: String
    @Environment(\.yardletSendFeedback) private var sendFeedback

    var body: some View {
        if let sendFeedback {
            Button(L10n.string("Send problem report")) {
                sendFeedback(.problem(surface: surface, harness: harness, failure: failure, message: message))
            }
            .buttonStyle(.link)
            .font(.caption)
            .parityPointer()
            .help(L10n.string("Tell the Yardlet team privately what happened"))
        }
    }
}
