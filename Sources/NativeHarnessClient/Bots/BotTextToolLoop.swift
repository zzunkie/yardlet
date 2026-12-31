import Foundation
import YardletAgentTools

struct BotTextToolLoop: Sendable {
    static let malformedTwice = "the bot's tool request could not be read twice, so no tool ran"
    static let tooManyRounds = "the bot asked for more tool rounds than one reply allows"

    let codec: BotTextToolCodec
    let tools: BotTextTools
    let send: @Sendable (String) async -> BotTurnResult

    func finish(_ first: BotTurnResult) async -> BotTurnResult {
        var result = first
        var total = Total(first)
        var rounds = 0
        var corrected = false
        while true {
            guard result.succeeded else {
                return total.ending(result, reply: Self.visible(of: result.reply, codec: codec))
            }
            switch codec.read(result.reply) {
            case let .reply(text):
                return total.ending(result, reply: text)
            case let .malformed(visible, reason):
                guard !corrected else {
                    return total.ending(result, reply: visible, outcome: .failed(Self.malformedTwice))
                }
                corrected = true
                result = await send(codec.correction(reason))
            case let .calls(visible, calls):
                guard rounds < BotLimits.textToolRounds else {
                    return total.ending(result, reply: visible, outcome: .failed(Self.tooManyRounds))
                }
                rounds += 1
                var outcomes: [(BotTextToolCall, AgentToolResult)] = []
                for call in calls { outcomes.append((call, await tools.call(call.tool, call.arguments))) }
                result = await send(codec.results(outcomes, round: rounds))
            }
            total.add(result)
        }
    }

    static func visible(of reply: String, codec: BotTextToolCodec) -> String {
        switch codec.read(reply) {
        case let .reply(text): text
        case let .calls(visible, _), let .malformed(visible, _): visible
        }
    }

    private struct Total {
        var events: [BotRunnerEvent]
        var usage: BotTurnUsage?

        init(_ first: BotTurnResult) {
            events = first.events
            usage = first.usage
        }

        mutating func add(_ result: BotTurnResult) {
            for event in result.events where !events.contains(event) { events.append(event) }
            guard let next = result.usage else { return }
            var sum = usage ?? BotTurnUsage()
            sum.inputTokens += next.inputTokens
            sum.outputTokens += next.outputTokens
            if let cost = next.costUSD { sum.costUSD = (sum.costUSD ?? 0) + cost }
            usage = sum
        }

        func ending(_ result: BotTurnResult, reply: String, outcome: BotTurnResult.Outcome? = nil) -> BotTurnResult {
            BotTurnResult(outcome: outcome ?? result.outcome, reply: reply, events: events, usage: usage)
        }
    }
}
