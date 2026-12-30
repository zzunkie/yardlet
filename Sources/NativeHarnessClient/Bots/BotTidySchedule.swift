import Foundation

@MainActor
final class BotTidySchedule: ScheduleDueSource {
    typealias Context = @MainActor (_ botID: String) async -> BotMemoryTidyContext?
    typealias Capabilities = @MainActor (_ botID: String) -> HarnessBotCapabilities?
    typealias Notify = @MainActor (BotProactiveNotice) -> Void

    let store: BotStateStore
    private let runner: any BotRunner
    private let quota: any BotQuotaAdvisor
    private let capabilities: Capabilities
    private let context: Context
    private let notify: Notify?
    private var pacedUntil: [String: Date] = [:]
    private var running: Set<String> = []

    init(store: BotStateStore, runner: any BotRunner, quota: any BotQuotaAdvisor = BotUnreadQuota(),
         capabilities: @escaping Capabilities, notify: Notify? = nil, context: @escaping Context) {
        self.store = store
        self.runner = runner
        self.quota = quota
        self.capabilities = capabilities
        self.notify = notify
        self.context = context
    }

    func nextLook(now: Date, calendar: Calendar) -> Date? {
        ((try? store.botIDs()) ?? []).compactMap { botID -> Date? in
            guard cleansUp(botID), let due = try? tidy(botID).dueAt() else { return nil }
            return max(due, pacedUntil[botID] ?? .distantPast)
        }.min()
    }

    func runDue(now: Date, calendar: Calendar) async {
        for botID in (try? store.botIDs()) ?? [] where !running.contains(botID) && cleansUp(botID) {
            guard let due = try? tidy(botID).dueAt(), due <= now, (pacedUntil[botID] ?? .distantPast) <= now,
                  let context = await context(botID) else { continue }
            guard await BotPacing.allows(.tidy, on: context.target, advisor: quota) else {
                pacedUntil[botID] = now.addingTimeInterval(BotLimits.quotaRecheck)
                continue
            }
            pacedUntil[botID] = nil
            running.insert(botID)
            let run = try? await tidy(botID).run(context)
            running.remove(botID)
            if run?.failure != nil { pacedUntil[botID] = now.addingTimeInterval(BotLimits.retryAfterFailure) }
            if let run, run.failure == nil, run.changed > 0 { notify?(.tidied(run)) }
        }
    }

    func undo(_ runID: String) throws -> BotMemoryTidyRun? {
        guard let run = try store.tidyRun(runID) else { return nil }
        return try tidy(run.botID).undo(runID)
    }

    private func tidy(_ botID: String) -> BotMemoryTidy {
        BotMemoryTidy(botID: botID, store: store, runner: runner)
    }

    private func cleansUp(_ botID: String) -> Bool {
        guard let revision = try? store.activeRevision(botID: botID),
              case let .success(document) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else { return false }
        return BotUnattended.cleansUp(document, on: capabilities(botID))
    }
}
