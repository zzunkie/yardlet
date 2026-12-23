import Foundation

struct UsageResetConfirmationState: Equatable {
    var title: String
    var resets: AccountUsageResets?
    var quotas: [AccountUsageMetric]
    var state: UsageResetState?
    var isChecking = false

    var isUsing: Bool { state == .using }

    var isAnswered: Bool {
        if case .answered? = state { true } else { false }
    }

    var hasFailed: Bool {
        if case .failed? = state { true } else { false }
    }

    var heading: String { L10n.string(isAnswered ? "Usage limit reset" : "Use a usage limit reset?") }

    var limitsTitle: String { L10n.string(isAnswered ? "Limits now:" : "Resets these limits now:") }

    var limits: [AccountUsageMetric] {
        let restores = resets?.restores ?? []
        return restores.isEmpty ? quotas : quotas.filter { restores.contains($0.id) }
    }

    var next: String? { isAnswered ? nil : resets?.next.map(UsageResetText.reset) }

    var left: String? { isAnswered ? nil : resets.map(UsageResetText.left(afterUse:)) }

    var answer: String? { state.flatMap(UsageResetText.answer) }

    var isTrouble: Bool {
        switch state {
        case .answered(.reset, _)?, .using?, nil: false
        case .answered?, .failed?: true
        }
    }

    var canUse: Bool { (resets?.availableCount ?? 0) > 0 && !isChecking }
}

@MainActor
extension UsageResetContext {
    func confirmation(of choice: AccountChoice) -> UsageResetConfirmationState {
        let current = store.choice(for: choice.harness, connection: choice.connection)
        return UsageResetConfirmationState(title: current.title + " · " + current.harness.displayName,
                                           resets: current.snapshot?.usageResets, quotas: current.quotas,
                                           state: store.usageResetStates[choice.id],
                                           isChecking: store.isChecking(choice))
    }

    func offeredCount(of choice: AccountChoice) -> Int? {
        guard let resets = store.choice(for: choice.harness, connection: choice.connection).snapshot?.usageResets,
              resets.availableCount > 0 || store.usageResetStates[choice.id] != nil else { return nil }
        return resets.availableCount
    }
}
