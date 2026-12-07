import Foundation

struct AntigravityAgentTurnFollower: Sendable {
    static let quietLimit: Duration = .seconds(300)

    static var waitingStepNotice: String {
        L10n.string("A step may be waiting for approval. Antigravity asks only while it answers a message, so send a message to continue.")
    }

    private let store: AntigravityConversationStore
    let conversationID: String
    private let quietLimit: Duration
    var stepsWaitForApproval: Bool
    private var responseStep: Int64?
    private var callsWithoutResult: [String] = []
    private(set) var position: UInt64
    let followsPrompt: Bool
    private var isAwake = false
    private var turnLines = Data()
    private var shown: [UUID: TranscriptEntryContent] = [:]
    private var isRunning = false
    private var streamsLive = false
    private var lastLine: ContinuousClock.Instant
    private(set) var redelivery: AntigravityRedelivery

    init(
        store: AntigravityConversationStore,
        conversationID: String,
        redelivery: AntigravityRedelivery = AntigravityRedelivery(),
        quietLimit: Duration = Self.quietLimit,
        stepsWaitForApproval: Bool = true,
        position: UInt64? = nil,
        followsPrompt: Bool = false
    ) {
        self.store = store
        self.conversationID = conversationID
        self.quietLimit = quietLimit
        self.stepsWaitForApproval = stepsWaitForApproval
        self.redelivery = redelivery
        self.followsPrompt = followsPrompt
        lastLine = .now
        self.position = position ?? store.transcriptURL(conversationID: conversationID).flatMap(Self.size(of:)) ?? 0
    }

    mutating func noteLiveStream(at now: ContinuousClock.Instant = .now) -> [HarnessEventPayload] {
        streamsLive = true
        lastLine = now
        guard !isRunning else { return [] }
        isRunning = true
        return [.sessionStatusChanged(.running)]
    }

    mutating func compactions() -> [HarnessEventPayload] {
        newLines().compactMap { line in
            guard let record = try? JSONDecoder().decode(JSONValue.self, from: line),
                  record["type"]?.stringValue == "CHECKPOINT" else { return nil }
            return .contextCompaction(AntigravityTranscriptParser.compaction(from: record))
        }
    }

    mutating func read(at now: ContinuousClock.Instant = .now) -> [HarnessEventPayload] {
        guard !followsPrompt else { return compactions() }
        let lines = newLines()
        guard !lines.isEmpty else { return settleIfQuiet(at: now) }
        var atRest: Bool?
        var outside: [HarnessEventPayload] = []
        var live: [HarnessEventPayload] = []
        for line in lines {
            guard let record = try? JSONDecoder().decode(JSONValue.self, from: line),
                  let type = record["type"]?.stringValue else { continue }
            isAwake = isAwake || type == "SYSTEM_MESSAGE"
            guard isAwake else {
                if type == "CHECKPOINT" {
                    outside.append(.contextCompaction(AntigravityTranscriptParser.compaction(from: record)))
                }
                continue
            }
            turnLines.append(line)
            turnLines.append(0x0A)
            guard type != "CHECKPOINT" else {
                if streamsLive { live.append(.contextCompaction(AntigravityTranscriptParser.compaction(from: record))) }
                atRest = atRest ?? false
                continue
            }
            let calls = record["tool_calls"]?.arrayValue ?? []
            if type == "PLANNER_RESPONSE" {
                responseStep = record["step_index"]?.integerValue
                callsWithoutResult = calls.map { $0["name"]?.stringValue ?? "" }
            } else if type == "GENERIC", !callsWithoutResult.isEmpty {
                callsWithoutResult.removeFirst()
            }
            atRest = type == "PLANNER_RESPONSE" && calls.isEmpty
        }
        guard let atRest else { return outside }
        lastLine = now
        var payloads: [HarnessEventPayload] = outside + (isRunning ? [] : [.sessionStatusChanged(.running)]) + live
        isRunning = true
        if !streamsLive {
            for entry in AntigravityTranscriptParser.entries(conversationID: conversationID, jsonl: turnLines)
            where shown[entry.id] != entry.content {
                let isNew = shown[entry.id] == nil
                shown[entry.id] = entry.content
                switch entry.content {
                case let .reasoning(text, _):
                    redelivery.expect(thought: text)
                    payloads.append(.reasoningCompleted(text))
                case let .assistant(text, _):
                    redelivery.expect(answer: text)
                    payloads.append(.assistantMessageCompleted(text))
                case let .activity(activity, _):
                    if isNew { redelivery.expectToolCall() }
                    payloads.append(.activityCompleted(activity))
                case let .compaction(compaction):
                    if isNew { payloads.append(.contextCompaction(compaction)) }
                default:
                    break
                }
            }
        }
        return atRest ? payloads + endTurn() : payloads
    }

    mutating func stop() -> [HarnessEventPayload] {
        isRunning ? endTurn() : []
    }

    private mutating func endTurn() -> [HarnessEventPayload] {
        isRunning = false
        streamsLive = false
        turnLines = Data()
        shown = [:]
        return [.turnCompleted, .sessionStatusChanged(.ready)]
    }

    private mutating func settleIfQuiet(at now: ContinuousClock.Instant) -> [HarnessEventPayload] {
        guard isRunning, lastLine.duration(to: now) >= quietLimit else { return [] }
        guard stepsWaitForApproval, let call = callsWithoutResult.first else {
            isRunning = false
            streamsLive = false
            return [.sessionStatusChanged(.ready)]
        }
        let row = HarnessActivity(
            id: "\(conversationID)-\(responseStep.map(String.init) ?? "step")-waiting",
            kind: "wait",
            title: L10n.string("Waiting for approval or still running"),
            detail: ConversationLineWording.mcpLabel(call) ?? call.replacingOccurrences(of: "_", with: " "),
            outcome: .stopped,
            output: Self.waitingStepNotice)
        return [.activityCompleted(row)] + endTurn()
    }

    private mutating func newLines() -> [Data] {
        guard let url = store.transcriptURL(conversationID: conversationID),
              let size = Self.size(of: url), size > position,
              let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: position)) != nil,
              let data = try? handle.readToEnd(),
              let end = data.lastIndex(of: 0x0A) else { return [] }
        let whole = data[..<end]
        position += UInt64(whole.count + 1)
        return whole.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
    }

    private static func size(of url: URL) -> UInt64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.uint64Value
    }
}

struct AntigravityRedelivery: Equatable, Sendable {
    private var thoughts: [String] = []
    private var answers: [String] = []
    private var toolCalls = 0
    private var dropped: Set<String> = []

    mutating func expect(thought: String) { thoughts.append(thought) }
    mutating func expect(answer: String) { answers.append(answer) }
    mutating func expectToolCall() { toolCalls += 1 }

    mutating func absorbs(_ update: JSONValue) -> Bool {
        switch update["sessionUpdate"]?.stringValue {
        case "agent_thought_chunk":
            return Self.take(update["content"]?["text"]?.stringValue, from: &thoughts) || giveUp()
        case "agent_message_chunk":
            return Self.take(update["content"]?["text"]?.stringValue, from: &answers) || giveUp()
        case "tool_call":
            guard toolCalls > 0, let id = update["toolCallId"]?.stringValue else { return giveUp() }
            toolCalls -= 1
            dropped.insert(id)
            return true
        case "tool_call_update":
            return update["toolCallId"]?.stringValue.map(dropped.contains) ?? false
        default:
            return false
        }
    }

    private static func take(_ chunk: String?, from expected: inout [String]) -> Bool {
        guard let chunk, let first = expected.first else { return false }
        let candidates = [
            chunk,
            String(chunk.drop(while: \.isWhitespace)),
            chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        guard let text = candidates.first(where: { first.hasPrefix($0) }) else { return false }
        let rest = String(first.dropFirst(text.count))
        if rest.isEmpty { expected.removeFirst() } else { expected[0] = rest }
        return true
    }

    private mutating func giveUp() -> Bool {
        self = AntigravityRedelivery()
        return false
    }
}
