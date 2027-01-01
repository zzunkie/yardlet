import Foundation
import YardletRemote

struct TaskContextUsageSnapshot: Codable, Equatable, Sendable {
    var providerSessionID: String?
    var recordedAt: Date
    var provider: HarnessProtocolUsage?
    var codex: CodexThreadTokenUsage?

    var isEmpty: Bool { provider == nil && codex == nil }

    static func encoded(_ snapshot: Self) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(snapshot), as: UTF8.self)
    }

    static func decoded(_ text: String) -> Self? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Self.self, from: Data(text.utf8))
    }
}

struct ClaudeTranscriptContextUsage: Equatable, Sendable {
    let model: String?
    let usedTokens: UInt64
    let timestamp: Date?

    static func latest(in chain: [JSONValue]) -> Self? {
        for value in chain.reversed() {
            if value["type"]?.stringValue == "system", value["subtype"]?.stringValue == "compact_boundary" {
                return nil
            }
            guard value["type"]?.stringValue == "assistant",
                  value["isSidechain"]?.boolValue != true,
                  value["isApiErrorMessage"]?.boolValue != true,
                  value["isUnmetered"]?.boolValue != true,
                  let message = value["message"], message["model"]?.stringValue != "<synthetic>",
                  let usage = message["usage"], usage.objectValue != nil else { continue }
            let counts = Self.counts(usage)
            let used = counts.input + counts.cacheCreation + counts.cacheRead
            guard used > 0 else { return nil }
            return Self(model: message["model"]?.stringValue, usedTokens: used,
                        timestamp: value["timestamp"]?.stringValue.flatMap(Self.date))
        }
        return nil
    }

    private static func counts(_ usage: JSONValue) -> (input: UInt64, cacheCreation: UInt64, cacheRead: UInt64) {
        func number(_ value: JSONValue?) -> UInt64? { ClaudeEventProjector.unsigned(value) }
        let own = (input: number(usage["input_tokens"]) ?? 0,
                   cacheCreation: number(usage["cache_creation_input_tokens"]) ?? 0,
                   cacheRead: number(usage["cache_read_input_tokens"]) ?? 0)
        guard own.input + own.cacheCreation + own.cacheRead > 0,
              let iteration = usage["iterations"]?.arrayValue?.last(where: {
                  !["advisor_message", "compaction"].contains($0["type"]?.stringValue ?? "")
              }),
              ["message", "fallback_message"].contains(iteration["type"]?.stringValue ?? ""),
              let input = number(iteration["input_tokens"]),
              number(iteration["output_tokens"]) != nil,
              let cacheCreation = number(iteration["cache_creation_input_tokens"]),
              let cacheRead = number(iteration["cache_read_input_tokens"]),
              input + cacheCreation + cacheRead > 0 else { return own }
        return (input, cacheCreation, cacheRead)
    }

    private static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

enum CodexRolloutTokenUsage {
    static let initialBytes = 1 << 20
    static let maximumBytes = 8 << 20

    static func latest(in file: URL) -> CodexThreadTokenUsage? {
        guard let handle = try? FileHandle.reading(file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        var budget = UInt64(initialBytes)
        while true {
            let start = size > budget ? size - budget : 0
            guard (try? handle.seek(toOffset: start)) != nil,
                  let data = try? handle.read(upToCount: Int(size - start)) else { return nil }
            if let usage = latest(inLines: data, startsMidLine: start > 0) { return usage }
            guard start > 0, budget < UInt64(maximumBytes) else { return nil }
            budget = min(budget * 2, UInt64(maximumBytes))
        }
    }

    static func latest(inLines data: Data, startsMidLine: Bool) -> CodexThreadTokenUsage? {
        var lines = data.split(separator: 10, omittingEmptySubsequences: true)
        if startsMidLine, !lines.isEmpty { lines.removeFirst() }
        let marker = Data(#""token_count""#.utf8)
        for line in lines.reversed() where line.range(of: marker) != nil {
            guard let value = ClaudeSubagentTranscriptReader.parseLine(Data(line)),
                  value["type"]?.stringValue == "event_msg",
                  value["payload"]?["type"]?.stringValue == "token_count",
                  let usage = tokenUsage(from: value["payload"]?["info"]) else { continue }
            return usage
        }
        return nil
    }

    static func tokenUsage(from info: JSONValue?) -> CodexThreadTokenUsage? {
        guard let info, info.objectValue != nil,
              let total = breakdown(info["total_token_usage"]),
              let last = breakdown(info["last_token_usage"]) else { return nil }
        return CodexThreadTokenUsage(total: total, last: last,
                                     modelContextWindow: info["model_context_window"]?.integerValue)
    }

    private static func breakdown(_ value: JSONValue?) -> CodexTokenUsageBreakdown? {
        guard let input = value?["input_tokens"]?.integerValue,
              let output = value?["output_tokens"]?.integerValue,
              let total = value?["total_tokens"]?.integerValue else { return nil }
        return CodexTokenUsageBreakdown(
            inputTokens: input,
            cachedInputTokens: value?["cached_input_tokens"]?.integerValue ?? 0,
            cacheWriteInputTokens: value?["cache_write_input_tokens"]?.integerValue ?? 0,
            outputTokens: output,
            reasoningOutputTokens: value?["reasoning_output_tokens"]?.integerValue ?? 0,
            totalTokens: total)
    }
}
