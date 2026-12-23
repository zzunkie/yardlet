import Foundation
import YardletRemote

extension RemoteUsageReset {
    var resets: AccountUsageResets {
        AccountUsageResets(availableCount: availableCount,
            resets: resetTitle != nil || expiresAt != nil ? [.init(title: resetTitle, expiresAt: expiresAt.map { Date(timeIntervalSince1970: Double($0) / 1000) })] : [])
    }
    var quotas: [AccountUsageMetric] {
        metrics.map { AccountUsageMetric(id: $0.id, label: $0.label, usedFraction: $0.usedFraction,
            detail: $0.detail, resetsAt: $0.resetsAt.map { Date(timeIntervalSince1970: Double($0) / 1000) }, evidence: .exactQuota, windowMinutes: $0.windowMinutes, model: $0.model) }
    }
    var localState: UsageResetState? {
        switch state {
        case "using": .using
        case "reset": .answered(.reset, left: left)
        case "nothingToReset": .answered(.nothingToReset, left: left)
        case "noResets": .answered(.noResets, left: left)
        case "failed": .failed(L10n.string("The host did not answer. Try again."))
        default: nil
        }
    }

    var offeredCount: Int? { availableCount > 0 || state != nil ? availableCount : nil }

    func confirmation(isPending: Bool, hasFailed: Bool) -> UsageResetConfirmationState {
        UsageResetConfirmationState(title: title, resets: resets, quotas: quotas, state: isPending ? .using
            : hasFailed ? .failed(L10n.string("The host did not answer. Try again.")) : localState)
    }
}
