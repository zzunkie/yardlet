import Foundation
import YardletRemote

struct TaskProviderNotices {
    var retry: HarnessProviderRetry?
    var limitWarning: HarnessRateLimit?
    var resumedAfterRestart = false
    var reconnecting = false
    var autoContinueResetsAt: Date?
    var autoContinueRefusals = 0
    var canContinue = false
    var switchError: String?
    var movingAccount: String?
    var account: @MainActor () -> AccountChoice.ID? = { nil }
    var accounts: @MainActor () -> UsageLimitAccounts? = { nil }
    var refreshAccounts: @MainActor () async -> Void = {}
    var continueWithAccount: @MainActor (ProviderConnection) -> Void = { _ in }
    var continueAfterPaymentRefusal: (@MainActor (ProviderConnection) -> Void)?
    var setAutoContinue: (@MainActor (_ enabled: Bool, _ resetsAt: Date) -> Void)?
    var continueAfterReset: (@MainActor (_ entryID: UUID) -> Void)?
    var hostUsageReset: (@MainActor () async -> RemoteUsageReset?)?
    var useHostUsageReset: @MainActor (String) async -> RemoteUsageReset? = { _ in nil }
    var usageReset: @MainActor () -> (choice: AccountChoice, context: UsageResetContext)? = { nil }
    var hostAccounts: (@MainActor () async -> [UsageLimitHostAccount])? = nil
    var continueWithHostAccount: @MainActor (_ accountID: String) -> Void = { _ in }
    var unarchive: (@MainActor () async -> Void)? = nil
}

extension TaskProviderNotices {
    @MainActor
    func paymentRecovery(for message: String, harness: HarnessKind) -> (name: String, resume: @MainActor () -> Void)? {
        guard canContinue, ProviderSignIn.needsSubscriptionPayment(message, harness: harness),
              let resume = continueAfterPaymentRefusal, let accounts = accounts(),
              let target = accounts.others.first(where: {
                  accounts.store.snapshot(for: harness, connection: TaskAccountSwitch.binding(for: $0))?.state == .signedIn
              })
        else { return nil }
        return (accounts.store.displayName(of: target), { resume(target) })
    }
}

struct UsageLimitHostAccount: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String?
}

struct UsageLimitAccounts {
    let session: SessionRecord
    let store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    let others: [ProviderConnection]
}

struct UsageResetContext {
    let store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
}
