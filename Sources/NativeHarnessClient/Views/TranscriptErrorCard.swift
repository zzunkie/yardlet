import SwiftUI

struct TranscriptErrorCard: View {
    let harness: HarnessKind
    /// A plain heading for a known failure category; the generic heading otherwise.
    var title: String? = nil
    let message: String
    let recoverable: Bool
    var onRetry: (() -> Void)? = nil
    var onEditRequest: (() -> Void)? = nil
    var onShowHarnessSettings: (() -> Void)? = nil
    /// The sign-in a card for a missing sign-in offers, in place of the harness's settings.
    var signIn: ConversationSignIn? = nil
    var providerNotices: TaskProviderNotices? = nil
    @State private var showsDetails = false
    @Environment(\.yardletReportProblem) private var reportProblem
    @Environment(\.yardletSendFeedback) private var sendFeedback
    @Environment(\.yardletFeedbackSurface) private var feedbackSurface

    private var asksToSignIn: Bool {
        !ProviderSignIn.needsSubscriptionPayment(message, harness: harness) && ProviderSignIn.asksToSignIn(message)
    }
    private var offeredSignIn: ConversationSignIn? { asksToSignIn ? signIn : nil }

    var body: some View {
        let recovery = providerNotices?.paymentRecovery(for: message, harness: harness)
        let summary = TranscriptRecoveryProjection.errorCardSummary(message, harness: harness)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 5) {
                    Text(TranscriptRecoveryProjection.errorCardTitle(title, message: message, harness: harness))
                        .font(.callout.weight(.semibold))
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Buttons, as the Codex app draws its Retry: a bare label here read as a heading.
            if onRetry != nil || onEditRequest != nil || onShowHarnessSettings != nil || offeredSignIn != nil
                || recovery != nil || sendFeedback != nil {
                ControlRowLayout(spacing: 8, rowSpacing: 8) {
                    recoveryActions(recovery)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if ProviderSignIn.needsSubscriptionPayment(message, harness: harness) {
                if message.contains("https://claude.ai/settings/billing"), let url = URL(string: "https://claude.ai/settings/billing") {
                    Link("claude.ai/settings/billing", destination: url).font(.callout)
                }
                if let failure = providerNotices?.switchError {
                    Text(failure).font(.caption).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup(L10n.string("Error details"), isExpanded: $showsDetails) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(recoverable ? L10n.string("Action failed") : L10n.string("Session failed"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(message)
                            .font(.system(.caption, design: .monospaced)).fontDesign(nil)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    HStack(spacing: 14) {
                        TranscriptCopyButton(title: L10n.string("Copy error details")) { message }
                        if let reportProblem {
                            // GitHub's bug report form with this message, for the person to read and submit.
                            Button {
                                reportProblem(harness: harness, message: message)
                            } label: {
                                Label(L10n.string("Report a Problem…"), systemImage: "exclamationmark.bubble")
                            }
                            .buttonStyle(.borderless)
                            .parityPointer()
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption)
        }
        .task(id: providerNotices?.canContinue) {
            if providerNotices?.canContinue == true, ProviderSignIn.needsSubscriptionPayment(message, harness: harness) {
                await providerNotices?.refreshAccounts()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(.red.opacity(0.18)) }
    }

    @ViewBuilder
    private func recoveryActions(_ recovery: (name: String, resume: @MainActor () -> Void)?) -> some View {
        if let recovery {
            Button(L10n.string("Continue with another account"), action: recovery.resume)
                .help(L10n.format("Continue with %@", recovery.name))
                .parityPointer()
        }
        if let offeredSignIn {
            Button(L10n.string("Sign in"), action: offeredSignIn.signIn)
                .parityProminentButton()
                .parityPointer()
            if let target = offeredSignIn.moveTo {
                Button(L10n.format("Continue with %@", target.name), action: target.action)
                    .parityPointer()
            }
        }
        if let onRetry {
            Button(L10n.string("Retry"), action: onRetry)
                .parityPointer()
        }
        if let onEditRequest {
            Button(L10n.string("Edit request"), action: onEditRequest)
                .parityPointer()
                .help(L10n.string("Restore this request to the composer without sending"))
        }
        if let onShowHarnessSettings, offeredSignIn == nil {
            Button(L10n.string("Harness settings"), action: onShowHarnessSettings)
                .parityPointer()
        }
        if let sendFeedback {
            // A private note to the Yardlet team with this error's kind and code, never its message.
            Button(L10n.string("Send problem report")) { sendFeedback(problemContext) }
                .parityPointer()
                .help(L10n.string("Tell the Yardlet team privately what happened"))
        }
    }

    private var problemContext: PrivateFeedbackContext {
        let kind = asksToSignIn ? "signIn" : recoverable ? "actionFailed" : "sessionFailed"
        return .problem(surface: feedbackSurface, harness: harness,
                        failure: .init(kind: kind, code: PrivateFeedbackContext.errorCode(in: message)))
    }
}
