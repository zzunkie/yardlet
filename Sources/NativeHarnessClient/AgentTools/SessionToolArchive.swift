import Foundation
import YardletAgentTools

enum SessionToolArchive {
    static let defaultSearchLimit = 10
    static let maximumSearchLimit = 50
    static let defaultNeighborWindow = 5
    static let maximumNeighborWindow = 20
    static let searchResultCharacterLimit = 32_000
    static let neighborCharacterLimit = 16_000
    static let neighborToolArgumentsLimit = 300
    static let neighborToolOutputLimit = 600
    static let ownRecordsNote = "The conversation archive can't be read now, so this comes from the task's own records, "
        + "which may hold less than the archive and number its positions differently."

    enum Request: Equatable, Sendable {
        case search(query: String, limit: Int)
        case neighbors(position: Int, window: Int)
    }

    static func parse(
        _ arguments: JSONValue,
        isExternalClient: Bool
    ) -> Result<Request?, AppModel.SessionToolError> {
        let queryValue = nonNull(arguments["query"])
        let limitValue = nonNull(arguments["limit"])
        let positionValue = nonNull(arguments["around_position"])
        let windowValue = nonNull(arguments["window"])
        guard queryValue != nil || limitValue != nil || positionValue != nil || windowValue != nil else {
            return .success(nil)
        }
        if isExternalClient {
            return .failure(AppModel.SessionToolError(
                message: "archive search is not available to external agents.",
                failure: AgentToolFailure(.refused, retry: .no)
            ))
        }
        if nonNull(arguments["cursor"]) != nil {
            return .failure(AppModel.SessionToolError(
                message: "cursor applies to turn paging, not query search or around_position.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
            ))
        }
        if queryValue != nil, positionValue != nil {
            return .failure(AppModel.SessionToolError(
                message: "pass either query or around_position, not both.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
            ))
        }
        if let queryValue {
            guard windowValue == nil else {
                return .failure(AppModel.SessionToolError(
                    message: "window applies to around_position, not query.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                ))
            }
            guard let raw = queryValue.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return .failure(AppModel.SessionToolError(
                    message: "query must be a non-empty string.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                ))
            }
            let limit: Int
            if let limitValue {
                guard let parsed = integer(limitValue), parsed >= 1 else {
                    return .failure(AppModel.SessionToolError(
                        message: "limit must be a positive integer.",
                        failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                    ))
                }
                limit = min(parsed, maximumSearchLimit)
            } else {
                limit = defaultSearchLimit
            }
            return .success(.search(query: raw, limit: limit))
        }
        if let positionValue {
            guard limitValue == nil else {
                return .failure(AppModel.SessionToolError(
                    message: "limit applies to query, not around_position.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                ))
            }
            guard let position = integer(positionValue), position >= 0 else {
                return .failure(AppModel.SessionToolError(
                    message: "around_position must be a non-negative integer.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                ))
            }
            let window: Int
            if let windowValue {
                guard let parsed = integer(windowValue), parsed >= 0 else {
                    return .failure(AppModel.SessionToolError(
                        message: "window must be a non-negative integer.",
                        failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
                    ))
                }
                window = min(parsed, maximumNeighborWindow)
            } else {
                window = defaultNeighborWindow
            }
            return .success(.neighbors(position: position, window: window))
        }
        return .failure(AppModel.SessionToolError(
            message: "limit requires query and window requires around_position.",
            failure: AgentToolFailure(.invalidArguments, retry: .withChanges)
        ))
    }

    static func neighborRange(around position: Int, window: Int, totalItems: Int) -> Range<Int> {
        guard totalItems > 0, position >= 0, window >= 0 else { return 0..<0 }
        let lower = position > window ? position - window : 0
        guard lower < totalItems else { return totalItems..<totalItems }
        let (plusWindow, overflow1) = position.addingReportingOverflow(window)
        let (exclusiveEnd, overflow2) = plusWindow.addingReportingOverflow(1)
        let upper = (overflow1 || overflow2) ? totalItems : min(totalItems, exclusiveEnd)
        return lower < upper ? lower..<upper : lower..<lower
    }

    static func inMemoryItems(
        taskID: UUID,
        records: [ConversationArchiveRecordInput]
    ) -> (items: [ConversationArchiveItem], searchableBySequence: [Int64: String]) {
        var items: [ConversationArchiveItem] = []
        var searchable: [Int64: String] = [:]
        items.reserveCapacity(records.count)
        for (index, record) in records.enumerated() {
            let seq = Int64(index + 1)
            items.append(ConversationArchiveItem(
                sequence: seq,
                taskID: taskID,
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(index + 1),
                position: index,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            ))
            searchable[seq] = record.searchableText
        }
        return (items, searchable)
    }

    static func formatSearchResults(
        query: String,
        hits: [ConversationArchiveSearchHit],
        totalItems: Int,
        characterLimit: Int = searchResultCharacterLimit
    ) -> String {
        let safeQuery = CredentialText.scrub(query)
        guard !hits.isEmpty else {
            return "Archive search for \"\(safeQuery)\": 0 matches (of \(totalItems) archived items). "
                + SessionToolText.untrustedNote
        }

        var blocks: [String] = []
        var used = 0
        var omitted = 0
        for (index, hit) in hits.enumerated() {
            let header = "\(index + 1). [pos \(hit.position) · seq \(hit.sequence)] "
                + "\(SessionToolText.iso(hit.timestamp)) · \(hit.speaker.rawValue) (\(hit.kind.rawValue))"
            let snippet = CredentialText.scrub(hit.snippet)
            let block = header + "\n" + snippet
            if !blocks.isEmpty, used + block.count + 2 > characterLimit {
                omitted = hits.count - index
                break
            }
            if blocks.isEmpty, block.count > characterLimit {
                blocks.append(String(block.prefix(characterLimit)) + "\n[cut at \(characterLimit) characters]")
                omitted = hits.count - 1
                break
            }
            blocks.append(block)
            used += block.count + 2
        }

        let noun = hits.count == 1 ? "match" : "matches"
        var summary = "Archive search for \"\(safeQuery)\": \(hits.count) \(noun) (of \(totalItems) archived items)."
        if omitted > 0 {
            summary += " Showing top \(blocks.count) (\(omitted) omitted to stay within \(characterLimit) characters)."
        }
        summary += " Pass around_position <position> to read neighboring items. " + SessionToolText.untrustedNote
        return summary + "\n\n" + blocks.joined(separator: "\n\n")
    }

    static func formatNeighbors(
        items: [ConversationArchiveItem],
        centerPosition: Int,
        totalItems: Int,
        characterLimit: Int = neighborCharacterLimit
    ) -> String {
        guard !items.isEmpty else {
            return "No archived items around position \(centerPosition) (of \(totalItems) archived items). "
                + SessionToolText.untrustedNote
        }

        var rendered = items.map { item -> (position: Int, text: String) in
            let speaker = ConversationArchiveSpeaker.classify(kind: item.kind, payload: item.payload)
            let marker = item.position == centerPosition ? " (match)" : ""
            let head = "[pos \(item.position) · seq \(item.sequence)]\(marker) "
                + "\(SessionToolText.iso(item.timestamp)) · \(speaker.rawValue) (\(item.kind.rawValue))"
            let body = renderItemBody(item)
            return (item.position, body.isEmpty ? head : head + "\n" + body)
        }

        while rendered.count > 1,
              rendered.reduce(0, { $0 + $1.text.count + 2 }) > characterLimit {
            let firstPos = rendered.first!.position
            let lastPos = rendered.last!.position
            let firstDist = centerPosition >= firstPos ? centerPosition - firstPos : firstPos - centerPosition
            let lastDist = centerPosition >= lastPos ? centerPosition - lastPos : lastPos - centerPosition
            if firstDist >= lastDist {
                rendered.removeFirst()
            } else {
                rendered.removeLast()
            }
        }

        var text = rendered.map(\.text).joined(separator: "\n\n")
        if text.count > characterLimit {
            text = String(text.prefix(characterLimit)) + "\n[cut at \(characterLimit) characters]"
        }

        let firstPos = rendered.first!.position
        let lastPos = rendered.last!.position
        var summary = "Showing archived items \(firstPos)–\(lastPos) of \(totalItems) (centered on position \(centerPosition))."
        if firstPos > 0 {
            summary += " Pass around_position \(firstPos - 1) for earlier items."
        }
        if lastPos + 1 < totalItems {
            summary += " Pass around_position \(lastPos + 1) for later items."
        }
        summary += " " + SessionToolText.untrustedNote
        return summary + "\n\n" + text
    }

    private static func renderItemBody(_ item: ConversationArchiveItem) -> String {
        switch item.kind {
        case .userMessage:
            let raw = SentContext.words(in: item.payload.text ?? "")
            var parts: [String] = []
            if let taskMessage = TaskMessage.parse(raw) {
                let sender = taskMessage.senderName.map { "\"\(CredentialText.scrub($0))\" " } ?? ""
                parts.append("From \(sender)(\(CredentialText.scrub(taskMessage.senderID))): \(CredentialText.scrub(taskMessage.body))")
                for quote in taskMessage.quotes {
                    parts.append("> \(CredentialText.scrub(quote.text))")
                }
            } else {
                let readable = ClaudeBashMessage.readableText(of: raw) ?? raw
                let scrubbed = CredentialText.scrub(readable).trimmingCharacters(in: .whitespacesAndNewlines)
                if !scrubbed.isEmpty { parts.append(scrubbed) }
            }
            if let attachments = item.payload.attachments, !attachments.isEmpty {
                let names = attachments.compactMap { $0.name ?? $0.location }.map(CredentialText.scrub)
                if !names.isEmpty { parts.append("[attachments: \(names.joined(separator: ", "))]") }
            }
            return parts.joined(separator: "\n")

        case .toolCall:
            guard let tool = item.payload.toolCall else {
                return CredentialText.scrub(item.payload.text ?? "")
            }
            var lines: [String] = []
            let statusSuffix = tool.status.map { $0 == "completed" ? "" : " (\($0))" } ?? ""
            lines.append("tool: \(CredentialText.scrub(tool.toolName))\(statusSuffix)")
            if let args = tool.arguments?.trimmingCharacters(in: .whitespacesAndNewlines), !args.isEmpty {
                lines.append("args: \(bounded(CredentialText.scrub(args), limit: neighborToolArgumentsLimit))")
            }
            if let out = tool.output?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty {
                lines.append("output: \(bounded(CredentialText.scrub(out), limit: neighborToolOutputLimit))")
            }
            return lines.joined(separator: "\n")

        case .assistantMessage, .plan, .reasoning, .permission, .error, .compaction, .usageLimit, .revision:
            let text = item.payload.text ?? item.payload.revision?.detail ?? ""
            return CredentialText.scrub(text).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }

    private static func nonNull(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null else { return nil }
        return value
    }

    private static func integer(_ value: JSONValue) -> Int? {
        switch value {
        case let .integer(number): Int(clamping: number)
        case let .number(number) where number.rounded() == number: Int(saturating: number)
        case let .string(text): Int(text)
        default: nil
        }
    }
}
