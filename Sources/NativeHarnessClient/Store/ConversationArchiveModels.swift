import Crypto
import Foundation

enum ConversationArchiveItemKind: String, Codable, Equatable, Hashable, Sendable {
    case userMessage
    case assistantMessage
    case reasoning
    case toolCall
    case plan
    case permission
    case error
    case compaction
    case usageLimit
    case revision
}

enum ConversationArchiveEnrollmentReason: String, Codable, Equatable, Hashable, Sendable {
    case started
    case opened
}

enum ConversationArchiveRevisionKind: String, Codable, Equatable, Hashable, Sendable {
    case edit
    case rewind
    case truncation
}

struct ConversationArchiveAttachment: Codable, Equatable, Hashable, Sendable {
    let location: String?
    let name: String?
    let mimeType: String?
    let byteCount: Int64?

    init(location: String? = nil, name: String? = nil, mimeType: String? = nil, byteCount: Int64? = nil) {
        self.location = location
        self.name = name
        self.mimeType = mimeType
        self.byteCount = byteCount
    }

    static func from(_ image: TranscriptImageAttachment) -> ConversationArchiveAttachment {
        let scrubbedName = image.name.map(CredentialText.scrub)
        guard let url = image.url else {
            return ConversationArchiveAttachment(location: nil, name: scrubbedName)
        }
        if url.scheme?.lowercased() == "data" {
            let mime = Self.dataURLMimeType(url.absoluteString)
            return ConversationArchiveAttachment(location: nil, name: scrubbedName ?? "Image", mimeType: mime)
        }
        let path = url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString
        return ConversationArchiveAttachment(location: CredentialText.scrub(path), name: scrubbedName)
    }

    static func fromPath(_ path: String, name: String? = nil, mimeType: String? = nil, byteCount: Int64? = nil) -> ConversationArchiveAttachment {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") {
            return ConversationArchiveAttachment(
                location: nil,
                name: name.map(CredentialText.scrub) ?? "Image",
                mimeType: mimeType ?? dataURLMimeType(trimmed),
                byteCount: byteCount
            )
        }
        return ConversationArchiveAttachment(
            location: trimmed.isEmpty ? nil : CredentialText.scrub(trimmed),
            name: name.map(CredentialText.scrub),
            mimeType: mimeType,
            byteCount: byteCount
        )
    }

    private static func dataURLMimeType(_ value: String) -> String? {
        guard value.lowercased().hasPrefix("data:") else { return nil }
        let afterScheme = value.dropFirst(5)
        guard let comma = afterScheme.firstIndex(of: ",") else { return nil }
        let header = afterScheme[..<comma]
        let mime = header.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return mime?.isEmpty == false ? mime : nil
    }
}

struct ConversationArchiveToolCall: Codable, Equatable, Hashable, Sendable {
    let callID: String
    let toolName: String
    let arguments: String?
    let output: String?
    let outputTruncated: Bool
    let originalOutputBytes: Int?
    let status: String?

    init(
        callID: String,
        toolName: String,
        arguments: String? = nil,
        output: String? = nil,
        outputTruncated: Bool = false,
        originalOutputBytes: Int? = nil,
        status: String? = nil
    ) {
        self.callID = callID
        self.toolName = toolName
        self.arguments = arguments
        self.output = output
        self.outputTruncated = outputTruncated
        self.originalOutputBytes = originalOutputBytes
        self.status = status
    }
}

struct ConversationArchiveRevision: Codable, Equatable, Hashable, Sendable {
    let kind: ConversationArchiveRevisionKind
    let affectedItemKey: String?
    let previousSequence: Int64?
    let droppedCount: Int?
    let detail: String?
    let rewoundToKey: String?

    init(
        kind: ConversationArchiveRevisionKind,
        affectedItemKey: String? = nil,
        previousSequence: Int64? = nil,
        droppedCount: Int? = nil,
        detail: String? = nil,
        rewoundToKey: String? = nil
    ) {
        self.kind = kind
        self.affectedItemKey = affectedItemKey
        self.previousSequence = previousSequence
        self.droppedCount = droppedCount
        self.detail = detail
        self.rewoundToKey = rewoundToKey
    }
}

struct ConversationArchivePayload: Codable, Equatable, Hashable, Sendable {
    var text: String?
    var attachments: [ConversationArchiveAttachment]?
    var toolCall: ConversationArchiveToolCall?
    var revision: ConversationArchiveRevision?
    var metadata: [String: String]?

    init(
        text: String? = nil,
        attachments: [ConversationArchiveAttachment]? = nil,
        toolCall: ConversationArchiveToolCall? = nil,
        revision: ConversationArchiveRevision? = nil,
        metadata: [String: String]? = nil
    ) {
        self.text = text
        self.attachments = attachments?.isEmpty == false ? attachments : nil
        self.toolCall = toolCall
        self.revision = revision
        self.metadata = metadata?.isEmpty == false ? metadata : nil
    }
}

struct ConversationArchiveTaskIdentity: Equatable, Hashable, Sendable {
    let taskID: UUID
    let harness: String
    let providerSessionID: String?
    let enrolledReason: ConversationArchiveEnrollmentReason

    init(
        taskID: UUID,
        harness: String,
        providerSessionID: String? = nil,
        enrolledReason: ConversationArchiveEnrollmentReason
    ) {
        self.taskID = taskID
        self.harness = harness
        self.providerSessionID = providerSessionID
        self.enrolledReason = enrolledReason
    }

    func following(_ earlier: Self?) -> Self {
        guard let earlier else { return self }
        return Self(taskID: taskID, harness: harness, providerSessionID: providerSessionID ?? earlier.providerSessionID,
                    enrolledReason: earlier.enrolledReason)
    }
}

struct ConversationArchiveTaskMetadata: Equatable, Hashable, Sendable {
    let taskID: UUID
    let harness: String
    let providerSessionID: String?
    let enrolledReason: ConversationArchiveEnrollmentReason
    let createdAt: Date
    let updatedAt: Date
    let itemCount: Int
}

struct ConversationArchiveRecordInput: Equatable, Sendable {
    let itemKey: String
    let kind: ConversationArchiveItemKind
    let timestamp: Date
    let isFinal: Bool
    let payload: ConversationArchivePayload
    let searchableText: String
    let contentHash: String

    init(
        itemKey: String,
        kind: ConversationArchiveItemKind,
        timestamp: Date,
        isFinal: Bool,
        payload: ConversationArchivePayload,
        searchableText: String
    ) {
        self.itemKey = itemKey
        self.kind = kind
        self.timestamp = timestamp
        self.isFinal = isFinal
        self.payload = payload
        self.searchableText = searchableText
        self.contentHash = Self.digest(kind: kind, payload: payload)
    }

    private static func digest(kind: ConversationArchiveItemKind, payload: ConversationArchivePayload) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payloadData = (try? encoder.encode(payload)) ?? Data()
        var material = Data(kind.rawValue.utf8)
        material.append(0)
        material.append(payloadData)
        return SHA256.hash(data: material).map { String(format: "%02x", $0) }.joined()
    }
}

struct ConversationArchiveItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    let sequence: Int64
    let taskID: UUID
    let itemKey: String
    let version: Int
    let orderKey: Double
    let position: Int
    let kind: ConversationArchiveItemKind
    let timestamp: Date
    let isFinal: Bool
    let payload: ConversationArchivePayload

    var id: Int64 { sequence }
}

enum ConversationArchiveSearchScope: Equatable, Sendable {
    case task(UUID)
    case allowedTasks(Set<UUID>)

    var taskIDs: [UUID] {
        switch self {
        case let .task(id):
            return [id]
        case let .allowedTasks(ids):
            return ids.sorted { $0.uuidString < $1.uuidString }
        }
    }
}

struct ConversationArchiveSearchQuery: Equatable, Sendable {
    let query: String
    let scope: ConversationArchiveSearchScope
    let limit: Int
    let kinds: Set<ConversationArchiveItemKind>?

    init(
        query: String,
        scope: ConversationArchiveSearchScope,
        limit: Int = 50,
        kinds: Set<ConversationArchiveItemKind>? = nil
    ) {
        self.query = query
        self.scope = scope
        self.limit = max(1, min(limit, 500))
        self.kinds = kinds
    }
}

struct ConversationArchiveSearchHit: Equatable, Hashable, Sendable {
    let taskID: UUID
    let sequence: Int64
    let itemKey: String
    let version: Int
    let position: Int
    let kind: ConversationArchiveItemKind
    let timestamp: Date
    let snippet: String
    let matchRangeInSnippet: Range<Int>?
}

enum ConversationArchiveTruncation {
    static let maxToolOutputBytes = 16 * 1024
    static let maxToolArgumentsBytes = 4 * 1024

    struct Result: Equatable, Sendable {
        let text: String
        let truncated: Bool
        let originalBytes: Int
    }

    static func scrubAndTruncate(_ text: String, maxBytes: Int) -> Result {
        let scrubbed = CredentialText.scrub(text)
        return truncateUTF8(scrubbed, maxBytes: maxBytes)
    }

    static func truncateUTF8(_ text: String, maxBytes: Int) -> Result {
        let totalBytes = text.utf8.count
        guard maxBytes > 0 else {
            return Result(text: "", truncated: totalBytes > 0, originalBytes: totalBytes)
        }
        guard totalBytes > maxBytes else {
            return Result(text: text, truncated: false, originalBytes: totalBytes)
        }

        let probeMarker = "\n... [truncated \(totalBytes) bytes] ...\n"
        let probeMarkerBytes = probeMarker.utf8.count
        guard maxBytes > probeMarkerBytes + 8 else {
            let head = prefixUTF8(text, maxBytes: maxBytes)
            return Result(text: head, truncated: true, originalBytes: totalBytes)
        }

        let contentBudget = maxBytes - probeMarkerBytes
        let headBudget = contentBudget / 2
        let tailBudget = contentBudget - headBudget
        let head = prefixUTF8(text, maxBytes: headBudget)
        let tail = suffixUTF8(text, maxBytes: tailBudget)
        let omitted = max(1, totalBytes - head.utf8.count - tail.utf8.count)
        let marker = "\n... [truncated \(omitted) bytes] ...\n"
        var combined = head + marker + tail
        if combined.utf8.count > maxBytes {
            let tighterBudget = max(0, maxBytes - marker.utf8.count)
            let tighterHead = prefixUTF8(text, maxBytes: tighterBudget / 2)
            let tighterTail = suffixUTF8(text, maxBytes: tighterBudget - tighterHead.utf8.count)
            combined = tighterHead + marker + tighterTail
        }
        return Result(text: combined, truncated: true, originalBytes: totalBytes)
    }

    private static func prefixUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text.index(after: index)
            let chunkBytes = text[index..<next].utf8.count
            if used + chunkBytes > maxBytes { break }
            used += chunkBytes
            end = next
        }
        return String(text[..<end])
    }

    private static func suffixUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var used = 0
        var start = text.endIndex
        var cursor = text.endIndex
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            let chunkBytes = text[prev..<cursor].utf8.count
            if used + chunkBytes > maxBytes { break }
            used += chunkBytes
            start = prev
            cursor = prev
        }
        return String(text[start...])
    }
}

enum ConversationArchiveSearchTokenizer {
    static let maxQueryBigrams = 16

    static func normalize(_ text: String) -> String {
        let composed = text.precomposedStringWithCanonicalMapping.lowercased()
        return composed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func terms(in normalizedText: String) -> [String] {
        normalizedText.split(separator: " ").map(String.init)
    }

    static func bigrams(of normalizedText: String) -> Set<String> {
        var result: Set<String> = []
        for token in normalizedText.split(separator: " ") {
            let chars = Array(token)
            guard chars.count >= 2 else { continue }
            for index in 0..<(chars.count - 1) {
                result.insert(String([chars[index], chars[index + 1]]))
            }
        }
        return result
    }

    static func queryBigrams(for normalizedQuery: String) -> [String] {
        var ordered: [String] = []
        var seen: Set<String> = []
        for token in normalizedQuery.split(separator: " ") {
            let chars = Array(token)
            guard chars.count >= 2 else { continue }
            for index in 0..<(chars.count - 1) {
                let gram = String([chars[index], chars[index + 1]])
                if seen.insert(gram).inserted { ordered.append(gram) }
            }
        }
        guard ordered.count > maxQueryBigrams else { return ordered }
        var sampled: [String] = []
        let lastIndex = ordered.count - 1
        for slot in 0..<maxQueryBigrams {
            let pick = (slot * lastIndex) / (maxQueryBigrams - 1)
            sampled.append(ordered[pick])
        }
        return sampled
    }

    static func matches(normalizedText: String, normalizedQuery: String, terms: [String]) -> (matched: Bool, exactPhrase: Bool) {
        guard !terms.isEmpty else { return (false, false) }
        if normalizedText.contains(normalizedQuery) {
            return (true, true)
        }
        for term in terms where !normalizedText.contains(term) {
            return (false, false)
        }
        return (true, false)
    }

    static func snippet(
        from originalText: String,
        normalizedQuery: String,
        terms: [String],
        beforeCharacters: Int = 60,
        afterCharacters: Int = 100
    ) -> (snippet: String, matchRange: Range<Int>?) {
        let collapsed = collapseWhitespacePreservingCase(originalText)
        guard !collapsed.isEmpty else { return ("", nil) }

        let composed = collapsed.precomposedStringWithCanonicalMapping
        let matchRange = findMatchRange(in: composed, normalizedQuery: normalizedQuery, terms: terms)
        let chars = Array(composed)

        guard let matchRange else {
            let end = min(chars.count, beforeCharacters + afterCharacters)
            let body = String(chars[0..<end])
            let text = end < chars.count ? body + "…" : body
            return (text, nil)
        }

        let matchStartOffset = composed.distance(from: composed.startIndex, to: matchRange.lowerBound)
        let matchEndOffset = composed.distance(from: composed.startIndex, to: matchRange.upperBound)

        let windowStart = max(0, matchStartOffset - beforeCharacters)
        let windowEnd = min(chars.count, matchEndOffset + afterCharacters)
        let prefix = windowStart > 0 ? "…" : ""
        let suffix = windowEnd < chars.count ? "…" : ""
        let slice = String(chars[windowStart..<windowEnd])
        let snippetText = prefix + slice + suffix

        let prefixCount = prefix.count
        let relativeStart = prefixCount + (matchStartOffset - windowStart)
        let relativeEnd = prefixCount + (matchEndOffset - windowStart)
        let range = relativeStart < relativeEnd ? relativeStart..<relativeEnd : nil
        return (snippetText, range)
    }

    private static func collapseWhitespacePreservingCase(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func findMatchRange(in composed: String, normalizedQuery: String, terms: [String]) -> Range<String.Index>? {
        if let exact = composed.range(of: normalizedQuery, options: [.caseInsensitive]) {
            return exact
        }
        for term in terms {
            if let hit = composed.range(of: term, options: [.caseInsensitive]) {
                return hit
            }
        }
        return nil
    }
}

enum ConversationArchiveProjection {
    static func records(from entries: [TranscriptEntry]) -> [ConversationArchiveRecordInput] {
        entries.map(record(from:))
    }

    static func record(from entry: TranscriptEntry) -> ConversationArchiveRecordInput {
        let itemKey = entry.id.uuidString
        let timestamp = entry.createdAt

        switch entry.content {
        case let .user(text, images):
            let scrubbed = CredentialText.scrub(text)
            let attachments = images?.map(ConversationArchiveAttachment.from)
            var metadata: [String: String] = [:]
            if let origin = entry.origin { metadata["origin"] = origin.rawValue }
            if entry.joinsRunningTurn == true { metadata["joinsRunningTurn"] = "true" }
            let payload = ConversationArchivePayload(text: scrubbed, attachments: attachments, metadata: metadata)
            let searchable = joinSearchable([scrubbed] + attachmentSearchableParts(attachments))
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .userMessage,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: searchable
            )

        case let .assistant(text, isStreaming):
            let scrubbed = CredentialText.scrub(text)
            let payload = ConversationArchivePayload(text: scrubbed)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .assistantMessage,
                timestamp: timestamp,
                isFinal: !isStreaming,
                payload: payload,
                searchableText: scrubbed
            )

        case let .reasoning(text, isStreaming):
            let scrubbed = CredentialText.scrub(text)
            let metadata: [String: String]? = entry.isProgressUpdate == true ? ["isProgressUpdate": "true"] : nil
            let payload = ConversationArchivePayload(text: scrubbed, metadata: metadata)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .reasoning,
                timestamp: timestamp,
                isFinal: !isStreaming,
                payload: payload,
                searchableText: scrubbed
            )

        case let .activity(activity, state):
            let toolName = CredentialText.scrub(activity.title.isEmpty ? activity.kind : activity.title)
            let rawArgs = activityArguments(activity)
            let boundedArgs = rawArgs.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let rawOutput = activityOutput(activity)
            let boundedOutput = rawOutput.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let attachments = activity.images?.map(ConversationArchiveAttachment.from)
            let toolCall = ConversationArchiveToolCall(
                callID: activity.id,
                toolName: toolName,
                arguments: boundedArgs,
                output: boundedOutput?.text,
                outputTruncated: boundedOutput?.truncated ?? false,
                originalOutputBytes: boundedOutput?.truncated == true ? boundedOutput?.originalBytes : nil,
                status: state.rawValue
            )
            var metadata: [String: String] = ["activityKind": activity.kind]
            if let outcome = activity.outcome { metadata["outcome"] = outcome.rawValue }
            if activity.isBackground == true { metadata["isBackground"] = "true" }
            let payload = ConversationArchivePayload(
                attachments: attachments,
                toolCall: toolCall,
                metadata: metadata
            )
            let searchable = joinSearchable(
                [toolName, boundedArgs, boundedOutput?.text] + attachmentSearchableParts(attachments)
            )
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: state != .running,
                payload: payload,
                searchableText: searchable
            )

        case let .permission(request, state):
            let parts = [request.title, request.command, request.detail].compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return CredentialText.scrub(value)
            }
            let summary = parts.joined(separator: "\n")
            var metadata: [String: String] = ["requestID": request.id, "state": state.rawValue]
            if let toolCallID = request.toolCallID { metadata["toolCallID"] = toolCallID }
            let payload = ConversationArchivePayload(text: summary, metadata: metadata)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .permission,
                timestamp: timestamp,
                isFinal: state != .pending,
                payload: payload,
                searchableText: summary
            )

        case let .plan(text):
            let scrubbed = CredentialText.scrub(text)
            let payload = ConversationArchivePayload(text: scrubbed)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .plan,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: scrubbed
            )

        case let .error(message, recoverable, transient):
            let scrubbed = CredentialText.scrub(message)
            var metadata = ["recoverable": recoverable ? "true" : "false"]
            if let transient { metadata["transient"] = transient ? "true" : "false" }
            let payload = ConversationArchivePayload(text: scrubbed, metadata: metadata)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .error,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: scrubbed
            )

        case let .compaction(compaction):
            let scrubbed = compaction.message.map(CredentialText.scrub)
            var metadata = ["phase": compaction.phase.rawValue]
            if let before = compaction.tokensBefore { metadata["tokensBefore"] = String(before) }
            if let after = compaction.tokensAfter { metadata["tokensAfter"] = String(after) }
            if compaction.whileIdle == true { metadata["whileIdle"] = "true" }
            let payload = ConversationArchivePayload(text: scrubbed, metadata: metadata)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .compaction,
                timestamp: timestamp,
                isFinal: compaction.phase != .started,
                payload: payload,
                searchableText: scrubbed ?? "context compaction"
            )

        case let .usageLimit(limit):
            let scrubbed = limit.message.map(CredentialText.scrub)
            var metadata: [String: String] = [:]
            if let window = limit.window { metadata["window"] = window.rawValue }
            if let model = limit.model { metadata["model"] = model }
            let payload = ConversationArchivePayload(text: scrubbed, metadata: metadata)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .usageLimit,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: scrubbed ?? "usage limit"
            )
        }
    }

    static func records(from state: CodexTaskState) -> [ConversationArchiveRecordInput] {
        guard let thread = state.thread else { return [] }
        var output: [ConversationArchiveRecordInput] = []

        for turn in thread.turns {
            let repeatsIDs = Set(turn.items.map(\.id)).count != turn.items.count
            let openingIndex = turn.items.firstIndex { item in
                guard case let .userMessage(message) = item.content else { return false }
                let sent = message.sentContent
                return (!sent.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !sent.images.isEmpty)
                    && !CodexAsyncQuestionReply.isSkip(sent.text)
            }
            let firstRequestIndex = turn.items.firstIndex {
                if case .userMessage = $0.content { return true }
                return false
            }
            let lastMessageIndex = turn.items.lastIndex {
                if case .agentMessage = $0.content { return true }
                return false
            }

            for (index, item) in turn.items.enumerated() {
                let itemUUID: UUID
                if index == openingIndex {
                    itemUUID = CodexTranscriptSnapshotProjection.turnEntryID(threadID: thread.id, turnID: turn.id)
                } else {
                    let occurrence = repeatsIDs ? turn.items[..<index].lazy.filter { $0.id == item.id }.count : 0
                    itemUUID = CodexTranscriptSnapshotProjection.itemEntryID(
                        threadID: thread.id,
                        turnID: turn.id,
                        itemID: item.id,
                        occurrence: occurrence
                    )
                }
                let itemKey = itemUUID.uuidString
                let isFinal = item.lifecycle != .inProgress
                let madeAt: Date? = switch item.content {
                case .agentMessage:
                    item.completedAt ?? item.startedAt ?? (index == lastMessageIndex ? turn.completedAt : nil)
                default:
                    item.startedAt ?? item.completedAt ?? (index == firstRequestIndex ? turn.startedAt : nil)
                }
                let timestamp = madeAt ?? TranscriptEntry.unrecordedTime

                if let mapped = codexItemRecord(item, itemKey: itemKey, timestamp: timestamp, isFinal: isFinal) {
                    output.append(mapped)
                }
            }

            if let error = turn.error?.stringValue,
               !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let errorKey = CodexTranscriptSnapshotProjection.errorEntryID(threadID: thread.id, turnID: turn.id).uuidString
                let scrubbed = CredentialText.scrub(error)
                let timestamp = turn.completedAt ?? turn.startedAt ?? TranscriptEntry.unrecordedTime
                output.append(ConversationArchiveRecordInput(
                    itemKey: errorKey,
                    kind: .error,
                    timestamp: timestamp,
                    isFinal: true,
                    payload: ConversationArchivePayload(text: scrubbed, metadata: ["recoverable": "false"]),
                    searchableText: scrubbed
                ))
            }
        }

        return output
    }

    private static func codexItemRecord(
        _ item: CodexItemState,
        itemKey: String,
        timestamp: Date,
        isFinal: Bool
    ) -> ConversationArchiveRecordInput? {
        switch item.content {
        case let .userMessage(message):
            let sent = message.sentContent
            let text = sent.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !sent.images.isEmpty, !CodexAsyncQuestionReply.isSkip(text) else { return nil }
            let scrubbed = CredentialText.scrub(text)
            let attachments = sent.images.isEmpty ? nil : sent.images.map(ConversationArchiveAttachment.from)
            let payload = ConversationArchivePayload(text: scrubbed, attachments: attachments)
            let searchable = joinSearchable([scrubbed] + attachmentSearchableParts(attachments))
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .userMessage,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: searchable
            )

        case let .agentMessage(message):
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let scrubbed = CredentialText.scrub(text)
            let payload = ConversationArchivePayload(text: scrubbed)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .assistantMessage,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: scrubbed
            )

        case let .plan(text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let scrubbed = CredentialText.scrub(trimmed)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .plan,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: ConversationArchivePayload(text: scrubbed),
                searchableText: scrubbed
            )

        case let .reasoning(summary, content):
            let text = CodexReasoningProjection.text(from: content) ?? CodexReasoningProjection.text(from: summary)
            guard let text, !text.isEmpty else { return nil }
            let scrubbed = CredentialText.scrub(text)
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .reasoning,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: ConversationArchivePayload(text: scrubbed),
                searchableText: scrubbed
            )

        case let .commandExecution(command):
            let argsRaw = command.workspacePath.isEmpty
                ? command.command
                : "\(command.command)\ncwd: \(command.workspacePath)"
            let args = ConversationArchiveTruncation.scrubAndTruncate(
                argsRaw, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes
            ).text
            let outputRes = command.aggregatedOutput.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: "commandExecution",
                arguments: args,
                output: outputRes?.text,
                outputTruncated: outputRes?.truncated ?? false,
                originalOutputBytes: outputRes?.truncated == true ? outputRes?.originalBytes : nil,
                status: command.status
            )
            var metadata: [String: String] = [:]
            if let exitCode = command.exitCode { metadata["exitCode"] = String(exitCode) }
            let payload = ConversationArchivePayload(toolCall: toolCall, metadata: metadata)
            let searchable = joinSearchable(["commandExecution", args, outputRes?.text])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .fileChange(change):
            let paths = change.changes.compactMap { $0["path"]?.stringValue }.filter { !$0.isEmpty }
            let argsRaw = paths.isEmpty ? nil : paths.joined(separator: "\n")
            let args = argsRaw.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let rawOutput = encodeJSON(JSONValue.array(change.changes))
            let outputRes = rawOutput.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: "fileChange",
                arguments: args,
                output: outputRes?.text,
                outputTruncated: outputRes?.truncated ?? false,
                originalOutputBytes: outputRes?.truncated == true ? outputRes?.originalBytes : nil,
                status: change.status
            )
            let payload = ConversationArchivePayload(toolCall: toolCall)
            let searchable = joinSearchable(["fileChange", args, outputRes?.text])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .mcpToolCall(mcp):
            let name = CredentialText.scrub(mcp.server.isEmpty ? mcp.tool : "\(mcp.server)/\(mcp.tool)")
            let argsRaw = encodeJSON(mcp.arguments)
            let args = argsRaw.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let rawOut = mcp.result.flatMap(encodeJSON) ?? mcp.error.flatMap(encodeJSON)
            let outputRes = rawOut.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: name,
                arguments: args,
                output: outputRes?.text,
                outputTruncated: outputRes?.truncated ?? false,
                originalOutputBytes: outputRes?.truncated == true ? outputRes?.originalBytes : nil,
                status: mcp.status
            )
            let payload = ConversationArchivePayload(toolCall: toolCall)
            let searchable = joinSearchable([name, args, outputRes?.text])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .dynamicToolCall(dynamic):
            let name = CredentialText.scrub(dynamic.namespace.map { "\($0)/\(dynamic.tool)" } ?? dynamic.tool)
            let argsRaw = encodeJSON(dynamic.arguments)
            let args = argsRaw.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let rawOut = dynamic.contentItems.isEmpty ? nil : encodeJSON(.array(dynamic.contentItems))
            let outputRes = rawOut.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: name,
                arguments: args,
                output: outputRes?.text,
                outputTruncated: outputRes?.truncated ?? false,
                originalOutputBytes: outputRes?.truncated == true ? outputRes?.originalBytes : nil,
                status: dynamic.status
            )
            let payload = ConversationArchivePayload(toolCall: toolCall)
            let searchable = joinSearchable([name, args, outputRes?.text])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .collaboration(collab):
            let name = CredentialText.scrub("collaboration/\(collab.tool)")
            let args = collab.prompt.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: name,
                arguments: args,
                output: nil,
                status: collab.status
            )
            let payload = ConversationArchivePayload(toolCall: toolCall)
            let searchable = joinSearchable([name, args])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .webSearch(query, _, results):
            let args = ConversationArchiveTruncation.scrubAndTruncate(
                query, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes
            ).text
            let rawOut = results.flatMap { $0.isEmpty ? nil : encodeJSON(.array($0)) }
            let outputRes = rawOut.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: "webSearch",
                arguments: args,
                output: outputRes?.text,
                outputTruncated: outputRes?.truncated ?? false,
                originalOutputBytes: outputRes?.truncated == true ? outputRes?.originalBytes : nil,
                status: isFinal ? "completed" : "running"
            )
            let payload = ConversationArchivePayload(toolCall: toolCall)
            let searchable = joinSearchable(["webSearch", args, outputRes?.text])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case let .imageView(path):
            let attachment = ConversationArchiveAttachment.fromPath(path)
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: "imageView",
                arguments: attachment.location,
                status: "completed"
            )
            let payload = ConversationArchivePayload(attachments: [attachment], toolCall: toolCall)
            let searchable = joinSearchable(["imageView", attachment.location, attachment.name])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: searchable
            )

        case let .imageGeneration(generation):
            let attachments = generation.savedPath.map { [ConversationArchiveAttachment.fromPath($0)] }
            let args = generation.revisedPrompt.map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolArgumentsBytes).text
            }
            let failureText = generation.failure.flatMap(encodeJSON).map {
                ConversationArchiveTruncation.scrubAndTruncate($0, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes)
            }
            let toolCall = ConversationArchiveToolCall(
                callID: item.id,
                toolName: "imageGeneration",
                arguments: args,
                output: failureText?.text,
                outputTruncated: failureText?.truncated ?? false,
                originalOutputBytes: failureText?.truncated == true ? failureText?.originalBytes : nil,
                status: generation.status
            )
            let payload = ConversationArchivePayload(attachments: attachments, toolCall: toolCall)
            let searchable = joinSearchable(["imageGeneration", args, failureText?.text] + attachmentSearchableParts(attachments))
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .toolCall,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload,
                searchableText: searchable
            )

        case .contextCompaction:
            let payload = ConversationArchivePayload(text: "Context compacted")
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .compaction,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: "Context compacted"
            )

        case let .notice(notice):
            let text = [notice.message, notice.details].compactMap { $0 }.joined(separator: "\n")
            let scrubbed = CredentialText.scrub(text)
            let payload = ConversationArchivePayload(text: scrubbed, metadata: ["noticeKind": notice.kind.rawValue])
            return ConversationArchiveRecordInput(
                itemKey: itemKey,
                kind: .error,
                timestamp: timestamp,
                isFinal: true,
                payload: payload,
                searchableText: scrubbed
            )

        case .hookPrompt, .subagentActivity, .sleep, .enteredReviewMode, .exitedReviewMode, .unknown:
            return nil
        }
    }

    private static func activityArguments(_ activity: HarnessActivity) -> String? {
        if let input = activity.input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return input
        }
        let diffPaths = activity.diffs.map(\.path).filter { !$0.isEmpty }
        if !diffPaths.isEmpty {
            return diffPaths.joined(separator: "\n")
        }
        if let detail = activity.detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, activity.output != nil {
            return detail
        }
        return nil
    }

    private static func activityOutput(_ activity: HarnessActivity) -> String? {
        var parts: [String] = []
        if let output = activity.output, !output.isEmpty {
            parts.append(output)
        }
        for diff in activity.diffs {
            if let unified = diff.unified, !unified.isEmpty {
                parts.append(unified)
            } else {
                let snippets = diff.replacements.compactMap { edit -> String? in
                    let old = edit.oldText ?? ""
                    let new = edit.newText ?? ""
                    guard !old.isEmpty || !new.isEmpty else { return nil }
                    return "- \(old)\n+ \(new)"
                }
                if !snippets.isEmpty {
                    parts.append("\(diff.path)\n" + snippets.joined(separator: "\n"))
                }
            }
        }
        if parts.isEmpty, let detail = activity.detail, !detail.isEmpty {
            parts.append(detail)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func attachmentSearchableParts(_ attachments: [ConversationArchiveAttachment]?) -> [String?] {
        guard let attachments else { return [] }
        return attachments.flatMap { [$0.name, $0.location] }
    }

    private static func joinSearchable(_ parts: [String?]) -> String {
        parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func encodeJSON(_ value: JSONValue) -> String? {
        if let string = value.stringValue { return string }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
