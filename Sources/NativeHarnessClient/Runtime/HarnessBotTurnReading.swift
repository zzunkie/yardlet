import Foundation

struct HarnessBotTurnReading {
    private var deltas = ""
    private var completed: [String] = []
    private var events: [BotRunnerEvent] = []
    private var usage: BotTurnUsage?

    var reply: String { completed.isEmpty ? deltas : completed.joined(separator: "\n\n") }

    mutating func read(_ event: HarnessEventEnvelope) -> BotTurnResult? {
        if Self.compacted(event), !events.contains(.compacted) { events.append(.compacted) }
        switch event.payload {
        case let .assistantDelta(text): deltas += text
        case let .assistantMessageCompleted(text): completed.append(text)
        case let .usageUpdated(reported): usage = Self.usage(reported)
        case .turnCompleted:
            return BotTurnResult(outcome: Self.outcome(of: event), reply: reply, events: events, usage: usage)
        case .turnStopped, .turnCutOff: return BotTurnResult(outcome: .cancelled, reply: reply, events: events, usage: usage)
        case let .error(message, recoverable, _) where !recoverable:
            return BotTurnResult(outcome: .failed(message), reply: reply, events: events, usage: usage)
        case .sessionStatusChanged(.failed): return ended("the agent stopped")
        default: break
        }
        return nil
    }

    func ended(_ reason: String) -> BotTurnResult {
        BotTurnResult(outcome: .failed(reason), reply: reply, events: events + [.disconnected], usage: usage)
    }

    static func usage(_ reported: HarnessProtocolUsage) -> BotTurnUsage {
        BotTurnUsage(inputTokens: Int(clamping: reported.inputTokens ?? 0), outputTokens: Int(clamping: reported.outputTokens ?? 0),
                     costUSD: reported.totalCostUSD)
    }

    static func compacted(_ events: [HarnessEventEnvelope]) -> Bool { events.contains(where: compacted) }

    static func disconnected(_ events: [HarnessEventEnvelope]) -> Bool {
        events.contains { if case .sessionStatusChanged(.failed) = $0.payload { true } else { false } }
    }

    static func compacted(_ event: HarnessEventEnvelope) -> Bool {
        switch event.payload {
        case let .contextCompaction(compaction): compaction.phase == .completed
        case let .activityCompleted(activity): activity.kind == "contextCompaction"
        default: false
        }
    }

    static func outcome(of event: HarnessEventEnvelope) -> BotTurnResult.Outcome {
        guard let raw = event.rawProviderEvent,
              let value = try? JSONDecoder().decode(JSONValue.self, from: raw) else { return .completed }
        let turn = value["params"]?["turn"]
        switch turn?["status"]?.stringValue {
        case "interrupted": return .cancelled
        case "failed": return .failed(turn?["error"]?["message"]?.stringValue ?? "the turn failed")
        default: break
        }
        if value["is_error"]?.boolValue == true { return .failed(value["result"]?.stringValue ?? "the turn failed") }
        return .completed
    }
}
