import Foundation

struct AccountUsageBotQuota: BotQuotaAdvisor {
    typealias Read = @Sendable (_ target: BotTarget) async -> [AccountUsageMetric]?

    let read: Read
    var now: @Sendable () -> Date = Date.init

    func fractionLeft(for target: BotTarget) async -> Double? {
        guard let usage = await read(target),
              let headroom = AccountRouting.headroom(of: usage, model: nil, now: now()) else { return nil }
        return headroom.windows.map(\.left).min()
    }
}
