import AppKit
import SwiftUI

private struct UsageResetContextKey: EnvironmentKey {
    static let defaultValue: UsageResetContext? = nil
}

extension EnvironmentValues {
    var usageResetContext: UsageResetContext? {
        get { self[UsageResetContextKey.self] }
        set { self[UsageResetContextKey.self] = newValue }
    }
}

struct UsageResetButton: View {
    enum Placement {
        case accountLimits
        case limitCard
    }

    let choice: AccountChoice
    var placement: Placement = .accountLimits
    @Environment(\.usageResetContext) private var context
    @State private var showsConfirmation = false

    var body: some View {
        if let context, let count = context.offeredCount(of: choice) {
            UsageResetButtonContent(count: count, placement: placement,
                showsConfirmation: Binding(get: { showsConfirmation }, set: { shown in
                    showsConfirmation = shown
                    if !shown { context.store.dismissUsageReset(for: choice) }
                })) {
                    UsageResetConfirmation(choice: choice, context: context) {
                        showsConfirmation = false
                        context.store.dismissUsageReset(for: choice)
                    }
                }
        }
    }
}

struct UsageResetButtonContent<Confirmation: View>: View {
    let count: Int
    var placement: UsageResetButton.Placement = .limitCard
    @Binding var showsConfirmation: Bool
    @ViewBuilder var confirmation: () -> Confirmation

    var body: some View {
        styled(Button { showsConfirmation = true } label: { label })
            .fixedSize()
            .parityPointer()
            .help(L10n.string("Use a reset to restore this account's usage limits now"))
            .popover(isPresented: $showsConfirmation, arrowEdge: .bottom, content: confirmation)
    }

    @ViewBuilder private func styled(_ button: some View) -> some View {
        switch placement {
        case .accountLimits: button.buttonStyle(.borderless)
        case .limitCard: button.limitActionStyle()
        }
    }

    @ViewBuilder private var label: some View {
        switch placement {
        case .accountLimits:
            Label(UsageResetText.available(count), systemImage: "arrow.counterclockwise")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ParityTheme.accent)
                .lineLimit(1)
        case .limitCard:
            Text(L10n.format("Use a reset (%lld left)", Int64(count)))
        }
    }
}

struct UsageResetConfirmation: View {
    let choice: AccountChoice
    let context: UsageResetContext
    let close: () -> Void

    var body: some View {
        UsageResetConfirmationContent(context.confirmation(of: choice), close: close,
            use: { Task { await context.store.useUsageReset(choice, runtimeSelections: context.runtimeSelections) } })
            .task { await context.store.check(choice, runtimeSelections: context.runtimeSelections) }
    }
}

struct UsageResetConfirmationContent: View {
    let shown: UsageResetConfirmationState
    let close: () -> Void
    let use: () -> Void

    init(_ shown: UsageResetConfirmationState, close: @escaping () -> Void, use: @escaping () -> Void) {
        self.shown = shown
        self.close = close
        self.use = use
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shown.heading).font(.headline)
                Text(shown.title)
                    .font(.callout).foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            if !shown.limits.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(shown.limitsTitle).font(.callout)
                    AccountLimitWindowList(metrics: shown.limits, reset: .time, fontSize: 11.5, rowSpacing: 6)
                }
            }
            if let left = shown.left {
                VStack(alignment: .leading, spacing: 3) {
                    if let next = shown.next { Text(next) }
                    Text(left).foregroundStyle(.secondaryText)
                }
                .font(.callout)
            }
            if let answer = shown.answer {
                Text(answer)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(shown.isTrouble ? AnyShapeStyle(Color.warningTint) : AnyShapeStyle(.primary))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if shown.hasFailed {
                    Text(L10n.string("Trying again sends the same request, so no more than one reset is used."))
                        .font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                if let purchaseURL = shown.resets?.purchaseURL {
                    Button(L10n.string("Buy an instant reset…")) { NSWorkspace.shared.open(purchaseURL) }
                        .parityLinkButton()
                        .help(L10n.string("Not a banked reset: buying one resets your limits at once. You pay on ChatGPT."))
                }
                Spacer(minLength: 12)
                buttons
            }
            .controlSize(.regular)
        }
        .padding(18)
        .frame(width: 380)
        .modalKeyboardScope(isBusy: shown.isUsing, dismiss: close)
    }

    @ViewBuilder private var buttons: some View {
        switch shown.state {
        case .using:
            ProgressView().controlSize(.small)
            Text(L10n.string("Resetting your limits…")).font(.callout).foregroundStyle(.secondaryText)
        case .answered?:
            Button(L10n.string("Done"), action: close).modalConfirm()
        case .failed?:
            Button(L10n.string("Cancel"), action: close)
            Button(L10n.string("Try again"), action: use).modalConfirm()
        case nil:
            Button(L10n.string("Cancel"), action: close)
            Button(L10n.string("Use Reset"), action: use)
                .modalConfirm()
                .disabled(!shown.canUse)
        }
    }
}
