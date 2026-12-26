import Foundation

enum ContextBundleSectionKind: String, Codable, Equatable, Hashable, Sendable {
    case initialRequest
    case userInstructionsAndDecisions
    case recentConversation
    case changedFiles
    case localArchiveSearchNote
    case custom

    var defaultOrder: Int {
        switch self {
        case .initialRequest: return 100
        case .userInstructionsAndDecisions: return 200
        case .recentConversation: return 300
        case .changedFiles: return 400
        case .localArchiveSearchNote: return 500
        case .custom: return 600
        }
    }

    var defaultID: String {
        switch self {
        case .initialRequest: return "initial-request"
        case .userInstructionsAndDecisions: return "user-instructions"
        case .recentConversation: return "recent-conversation"
        case .changedFiles: return "changed-files"
        case .localArchiveSearchNote: return "local-archive-note"
        case .custom: return "custom"
        }
    }

    var defaultTitle: String {
        switch self {
        case .initialRequest: return "Initial Request"
        case .userInstructionsAndDecisions: return "Person's Instructions and Decisions"
        case .recentConversation: return "Recent Conversation"
        case .changedFiles: return "Changed Files"
        case .localArchiveSearchNote: return "Local History Note"
        case .custom: return "Additional Context"
        }
    }
}

struct ContextBundleAdditionalSection: Codable, Equatable, Hashable, Sendable, Identifiable {
    enum Placement: Codable, Equatable, Hashable, Sendable {
        case before(ContextBundleSectionKind)
        case after(ContextBundleSectionKind)
        case customOrder(Int)

        var resolvedOrder: Int {
            switch self {
            case let .before(kind):
                return kind.defaultOrder - 10
            case let .after(kind):
                return kind.defaultOrder + 10
            case let .customOrder(order):
                return order
            }
        }
    }

    let id: String
    let title: String
    let content: String
    let placement: Placement
    let priority: Int
    let itemCount: Int

    init(
        id: String,
        title: String,
        content: String,
        placement: Placement = .after(.changedFiles),
        priority: Int = 0,
        itemCount: Int = 1
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.placement = placement
        self.priority = priority
        self.itemCount = max(0, itemCount)
    }
}

struct ContextBundleConfiguration: Codable, Equatable, Hashable, Sendable {
    static let defaultTokenBudget = 16_000
    static let defaultShortUserMessageCharacterLimit = 20
    static let defaultMaxAttachedAgentExcerptCharacters = 2_000
    static let defaultLocalArchiveSearchNote =
        "Older conversation history and any omitted details remain stored in Yardlet's local conversation archive and can be searched locally."

    let tokenBudget: Int
    let shortUserMessageCharacterLimit: Int
    let maxAttachedAgentExcerptCharacters: Int
    let localArchiveSearchNote: String

    static let `default` = ContextBundleConfiguration()

    init(
        tokenBudget: Int = Self.defaultTokenBudget,
        shortUserMessageCharacterLimit: Int = Self.defaultShortUserMessageCharacterLimit,
        maxAttachedAgentExcerptCharacters: Int = Self.defaultMaxAttachedAgentExcerptCharacters,
        localArchiveSearchNote: String = Self.defaultLocalArchiveSearchNote
    ) {
        self.tokenBudget = max(0, tokenBudget)
        self.shortUserMessageCharacterLimit = max(0, shortUserMessageCharacterLimit)
        self.maxAttachedAgentExcerptCharacters = max(0, maxAttachedAgentExcerptCharacters)
        self.localArchiveSearchNote = localArchiveSearchNote
    }
}

struct ContextBundleSection: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let kind: ContextBundleSectionKind
    let title: String
    let order: Int
    let body: String
    let estimatedTokens: Int
    let includedItemCount: Int
    let omittedItemCount: Int
}

struct ContextBundleSectionManifest: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let kind: ContextBundleSectionKind
    let title: String
    let order: Int
    let includedItemCount: Int
    let omittedItemCount: Int
    let estimatedTokens: Int
    let isPresent: Bool
}

struct ContextBundleOmissionRecord: Codable, Equatable, Hashable, Sendable {
    enum Category: String, Codable, Equatable, Hashable, Sendable {
        case agentReplies
        case userMessages
        case initialRequest
        case changedFiles
        case additionalSection
        case reasoning
        case toolOutputs
        case permissions
        case systemEvents
    }

    let category: Category
    let count: Int
    let reason: String
    let firstOmittedItemKey: String?
    let lastOmittedItemKey: String?

    init(
        category: Category,
        count: Int,
        reason: String,
        firstOmittedItemKey: String? = nil,
        lastOmittedItemKey: String? = nil
    ) {
        self.category = category
        self.count = count
        self.reason = reason
        self.firstOmittedItemKey = firstOmittedItemKey
        self.lastOmittedItemKey = lastOmittedItemKey
    }
}

struct ContextBundleManifest: Codable, Equatable, Hashable, Sendable {
    let tokenBudget: Int
    let estimatedTokens: Int
    let sourceItemCount: Int

    let totalUserMessages: Int
    let includedUserMessages: Int
    let omittedUserMessages: Int

    let totalAgentReplies: Int
    let includedAgentReplies: Int
    let omittedAgentReplies: Int

    let shortUserMessagesWithAttachedContext: Int

    let totalChangedFiles: Int
    let includedChangedFiles: Int
    let omittedChangedFiles: Int

    let excludedReasoningCount: Int
    let excludedToolCallCount: Int
    let excludedPermissionCount: Int
    let excludedOtherCount: Int

    let omittedAdditionalSectionIDs: [String]
    let omissions: [ContextBundleOmissionRecord]
    let sections: [ContextBundleSectionManifest]

    var hasOmissions: Bool {
        omittedUserMessages > 0
            || omittedAgentReplies > 0
            || omittedChangedFiles > 0
            || !omittedAdditionalSectionIDs.isEmpty
    }
}

struct ContextBundle: Codable, Equatable, Hashable, Sendable {
    let renderedText: String
    let sections: [ContextBundleSection]
    let changedFiles: [String]
    let manifest: ContextBundleManifest

    var isEmpty: Bool {
        renderedText.isEmpty
    }
}

enum ContextBundleTokenEstimator {
    static func estimate(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var asciiBytes = 0
        var nonASCIIScalars = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                asciiBytes += 1
            } else {
                nonASCIIScalars += 1
            }
        }
        let asciiTokens = (asciiBytes + 3) / 4
        return asciiTokens + nonASCIIScalars
    }
}

enum ContextBundleBuilder {
    struct BuildOutput: Equatable, Sendable {
        let bundle: ContextBundle
        let includedMessages: [SideChatContext.Message]
        let allNormalizedMessages: [SideChatContext.Message]
    }

    private struct NormalizedMessage {
        enum Kind: Equatable {
            case user
            case agent(role: String)
        }

        let itemKey: String
        let kind: Kind
        let text: String

        var role: String {
            switch kind {
            case .user: return "user"
            case let .agent(role): return role
            }
        }

        var isUser: Bool {
            if case .user = kind { return true }
            return false
        }
    }

    private struct NormalizedConversation {
        var sourceItemCount: Int = 0
        var messages: [NormalizedMessage] = []
        var changedFiles: [String] = []
        var seenChangedFiles: Set<String> = []
        var excludedReasoningCount: Int = 0
        var excludedToolCallCount: Int = 0
        var excludedPermissionCount: Int = 0
        var excludedOtherCount: Int = 0

        mutating func addChangedFile(_ rawPath: String) {
            let trimmed = CredentialText.scrub(rawPath).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenChangedFiles.insert(trimmed).inserted else { return }
            changedFiles.append(trimmed)
        }
    }

    private struct PreparedUserInstruction {
        let messageIndex: Int
        let userNumber: Int
        let itemKey: String
        let text: String
        let attachedPrecedingParagraph: String?
        let renderedBlock: String
        let tokenCost: Int
    }

    private struct PreparedAdditionalSection {
        let section: ContextBundleAdditionalSection
        let insertionIndex: Int
        let resolvedOrder: Int
        let scrubbedBody: String
        let tokenCost: Int
    }

    private struct LayoutPlan {
        var keepInitialRequest: Bool
        var keptFollowUpUserCount: Int
        var keptAgentReplyCount: Int
        var keptChangedFileCount: Int
        var keptAdditionalIndices: Set<Int>
    }

    private static let fileModifyingToolNames: Set<String> = [
        "edit",
        "multiedit",
        "write",
        "notebookedit",
        "delete",
        "move",
        "filechange",
        "file_change",
        "edit_file",
        "write_file",
        "create_file",
        "apply_patch",
        "patch",
        "replace_file_content",
        "multi_replace_file_content",
        "write_to_file"
    ]

    private static let failedStatuses: Set<String> = [
        "failed",
        "declined",
        "rejected",
        "stopped",
        "error"
    ]

    private static let filePathJSONKeys: [String] = [
        "file_path",
        "notebook_path",
        "path",
        "filePath",
        "absolute_path",
        "target_file",
        "TargetFile",
        "Path"
    ]

    static func build(
        from archiveItems: [ConversationArchiveItem],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        buildDetailed(
            from: archiveItems,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func build(
        fromArchiveStore store: any ConversationArchiveStore,
        taskID: UUID,
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) async throws -> ContextBundle {
        let items = try await store.loadItems(for: taskID)
        return build(
            from: items,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func build(
        from entries: [TranscriptEntry],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        buildDetailed(
            from: entries,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func build(
        from state: CodexTaskState,
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        let records = ConversationArchiveProjection.records(from: state)
        let syntheticTaskID = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()
        let items = records.enumerated().map { index, record in
            ConversationArchiveItem(
                sequence: Int64(index + 1),
                taskID: syntheticTaskID,
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(index + 1),
                position: index,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }
        return build(
            from: items,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func build(
        fromLegacyMessages messages: [SideChatContext.Message],
        changedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        var normalized = normalizeLegacyMessages(messages)
        for path in changedFiles {
            normalized.addChangedFile(path)
        }
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func buildDetailed(
        from entries: [TranscriptEntry],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> BuildOutput {
        let normalized = normalizeTranscriptEntries(entries)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func buildDetailed(
        from archiveItems: [ConversationArchiveItem],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> BuildOutput {
        let active = activeArchiveItems(from: archiveItems)
        let normalized = normalizeArchiveItems(active, rawCount: archiveItems.count)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func lastParagraph(of text: String, maxCharacters: Int? = nil) -> String? {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var paragraphs: [[String]] = []
        var current: [String] = []
        var activeFence: String? = nil

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                current.append(line)
                if trimmed.hasPrefix(fence) {
                    activeFence = nil
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                activeFence = "```"
                current.append(line)
                continue
            }
            if trimmed.hasPrefix("~~~") {
                activeFence = "~~~"
                current.append(line)
                continue
            }
            if trimmed.isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }
        guard let last = paragraphs.last else { return nil }
        let joined = last.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        if let maxCharacters, maxCharacters > 0, joined.count > maxCharacters {
            return "..." + String(joined.suffix(maxCharacters))
        }
        return joined
    }

    private static func activeArchiveItems(from items: [ConversationArchiveItem]) -> [ConversationArchiveItem] {
        guard !items.isEmpty else { return [] }
        let byLogOrder = items.sorted { lhs, rhs in
            if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
            if lhs.orderKey != rhs.orderKey { return lhs.orderKey < rhs.orderKey }
            return lhs.itemKey < rhs.itemKey
        }

        var activeKeys: [String] = []
        var activeKeySet: Set<String> = []
        var latestByKey: [String: ConversationArchiveItem] = [:]
        var orderByKey: [String: Double] = [:]
        var maxActiveOrderKey = -Double.greatestFiniteMagnitude

        for item in byLogOrder {
            if item.kind == .revision {
                if let revision = item.payload.revision {
                    if let target = revision.rewoundToKey {
                        if target.isEmpty {
                            activeKeys.removeAll()
                            activeKeySet.removeAll()
                            maxActiveOrderKey = -Double.greatestFiniteMagnitude
                        } else if let idx = activeKeys.lastIndex(of: target) {
                            for dropped in activeKeys[(idx + 1)...] { activeKeySet.remove(dropped) }
                            activeKeys.removeSubrange((idx + 1)...)
                            maxActiveOrderKey = activeKeys.last.flatMap { orderByKey[$0] } ?? -Double.greatestFiniteMagnitude
                        }
                    } else if revision.kind == .rewind || revision.kind == .truncation {
                        if let affected = revision.affectedItemKey,
                           let idx = activeKeys.lastIndex(of: affected) {
                            for dropped in activeKeys[(idx + 1)...] { activeKeySet.remove(dropped) }
                            activeKeys.removeSubrange((idx + 1)...)
                            maxActiveOrderKey = activeKeys.last.flatMap { orderByKey[$0] } ?? -Double.greatestFiniteMagnitude
                        } else {
                            activeKeys.removeAll()
                            activeKeySet.removeAll()
                            maxActiveOrderKey = -Double.greatestFiniteMagnitude
                        }
                    }
                }
                continue
            }

            if let existing = latestByKey[item.itemKey] {
                if item.version >= existing.version {
                    latestByKey[item.itemKey] = item
                }
            } else {
                latestByKey[item.itemKey] = item
            }

            if activeKeySet.insert(item.itemKey).inserted {
                orderByKey[item.itemKey] = item.orderKey
                if activeKeys.isEmpty || item.orderKey >= maxActiveOrderKey {
                    activeKeys.append(item.itemKey)
                    maxActiveOrderKey = item.orderKey
                } else if let insertAt = activeKeys.firstIndex(where: { (orderByKey[$0] ?? .greatestFiniteMagnitude) > item.orderKey }) {
                    activeKeys.insert(item.itemKey, at: insertAt)
                } else {
                    activeKeys.append(item.itemKey)
                    maxActiveOrderKey = item.orderKey
                }
            }
        }

        return activeKeys.compactMap { latestByKey[$0] }
    }

    private static func normalizeArchiveItems(_ items: [ConversationArchiveItem], rawCount: Int) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: rawCount)
        for item in items {
            switch item.kind {
            case .userMessage:
                let rawText = item.payload.text ?? ""
                let readable = ClaudeBashMessage.readableText(of: rawText) ?? rawText
                let scrubbed = CredentialText.scrub(readable)
                let attachmentNames = (item.payload.attachments ?? []).compactMap { attachment -> String? in
                    let candidate = attachment.name ?? attachment.location
                    guard let candidate, !candidate.isEmpty else { return nil }
                    return CredentialText.scrub(candidate)
                }
                let combined: String
                if attachmentNames.isEmpty {
                    combined = scrubbed
                } else {
                    combined = ([scrubbed].filter { !$0.isEmpty } + attachmentNames).joined(separator: "\n")
                }
                guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: item.itemKey, kind: .user, text: combined))

            case .assistantMessage:
                let scrubbed = CredentialText.scrub(item.payload.text ?? "")
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: item.itemKey, kind: .agent(role: "assistant"), text: scrubbed))

            case .plan:
                let scrubbed = CredentialText.scrub(item.payload.text ?? "")
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: item.itemKey, kind: .agent(role: "assistant-plan"), text: scrubbed))

            case .toolCall:
                result.excludedToolCallCount += 1
                if let toolCall = item.payload.toolCall {
                    for path in extractChangedFiles(from: toolCall, metadata: item.payload.metadata) {
                        result.addChangedFile(path)
                    }
                }

            case .reasoning:
                result.excludedReasoningCount += 1

            case .permission:
                result.excludedPermissionCount += 1

            case .error, .compaction, .usageLimit, .revision:
                result.excludedOtherCount += 1
            }
        }
        return result
    }

    private static func normalizeTranscriptEntries(_ entries: [TranscriptEntry]) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: entries.count)
        for entry in entries {
            let key = entry.id.uuidString
            switch entry.content {
            case let .user(text, images):
                let readable = ClaudeBashMessage.readableText(of: text) ?? text
                let scrubbed = CredentialText.scrub(readable)
                let names = (images ?? []).map { CredentialText.scrub($0.name ?? "Image") }
                let combined: String
                if names.isEmpty {
                    combined = scrubbed
                } else {
                    combined = ([scrubbed].filter { !$0.isEmpty } + names).joined(separator: "\n")
                }
                guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: key, kind: .user, text: combined))

            case let .assistant(text, _):
                let scrubbed = CredentialText.scrub(text)
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: key, kind: .agent(role: "assistant"), text: scrubbed))

            case let .plan(text):
                let scrubbed = CredentialText.scrub(text)
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: key, kind: .agent(role: "assistant-plan"), text: scrubbed))

            case let .activity(activity, state):
                result.excludedToolCallCount += 1
                guard state != .failed, state != .stopped, activity.outcome == nil else { continue }
                for diff in activity.diffs {
                    result.addChangedFile(diff.path)
                }
                if isFileModifyingTool(activity.title) || isFileModifyingTool(activity.kind) {
                    let toolName = activity.title.isEmpty ? activity.kind : activity.title
                    if let input = activity.input {
                        for path in extractFilePaths(fromArguments: input, toolName: toolName, activityKind: activity.kind) {
                            result.addChangedFile(path)
                        }
                    } else if activity.diffs.isEmpty, let detail = activity.detail {
                        for path in extractFilePaths(fromArguments: detail, toolName: toolName, activityKind: activity.kind) {
                            result.addChangedFile(path)
                        }
                    }
                }

            case .reasoning:
                result.excludedReasoningCount += 1

            case .permission:
                result.excludedPermissionCount += 1

            case .error, .compaction, .usageLimit:
                result.excludedOtherCount += 1
            }
        }
        return result
    }

    private static func normalizeLegacyMessages(_ messages: [SideChatContext.Message]) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: messages.count)
        for (index, message) in messages.enumerated() {
            let key = "legacy-\(index)"
            let scrubbed = CredentialText.scrub(message.text)
            switch message.role {
            case "user":
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: key, kind: .user, text: scrubbed))
            case "assistant", "assistant-plan":
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                result.messages.append(NormalizedMessage(itemKey: key, kind: .agent(role: message.role), text: scrubbed))
            case "tool-summary":
                result.excludedToolCallCount += 1
            default:
                result.excludedOtherCount += 1
            }
        }
        return result
    }

    private static func isFileModifyingTool(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        if fileModifyingToolNames.contains(trimmed) { return true }
        if let lastComponent = trimmed.split(separator: "/").last.map(String.init),
           fileModifyingToolNames.contains(lastComponent) {
            return true
        }
        if let firstWord = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init),
           fileModifyingToolNames.contains(firstWord) {
            return true
        }
        return false
    }

    private static func extractChangedFiles(
        from toolCall: ConversationArchiveToolCall,
        metadata: [String: String]?
    ) -> [String] {
        if let status = toolCall.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           failedStatuses.contains(status) {
            return []
        }
        if let outcome = metadata?["outcome"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           failedStatuses.contains(outcome) {
            return []
        }
        let activityKind = metadata?["activityKind"] ?? ""
        let modifying = isFileModifyingTool(toolCall.toolName) || isFileModifyingTool(activityKind)
        guard modifying else { return [] }

        var paths: [String] = []
        if let arguments = toolCall.arguments, !arguments.isEmpty {
            paths.append(contentsOf: extractFilePaths(
                fromArguments: arguments,
                toolName: toolCall.toolName,
                activityKind: activityKind
            ))
        }
        if paths.isEmpty,
           toolCall.toolName.lowercased() == "filechange" || activityKind.lowercased() == "filechange",
           let output = toolCall.output,
           output.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("["),
           let data = output.data(using: .utf8),
           let items = try? JSONDecoder().decode([JSONValue].self, from: data) {
            for entry in items {
                if let path = entry["path"]?.stringValue, !path.isEmpty {
                    paths.append(path)
                }
                if let moved = entry["kind"]?["move_path"]?.stringValue, !moved.isEmpty {
                    paths.append(moved)
                }
            }
        }
        return paths
    }

    private static func extractFilePaths(
        fromArguments arguments: String,
        toolName: String,
        activityKind: String = ""
    ) -> [String] {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let object = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            var found: [String] = []
            for key in filePathJSONKeys {
                if let value = object[key]?.stringValue, !value.isEmpty {
                    found.append(value)
                }
            }
            if let changes = object["changes"]?.arrayValue {
                for change in changes {
                    if let path = change["path"]?.stringValue, !path.isEmpty {
                        found.append(path)
                    }
                    if let moved = change["kind"]?["move_path"]?.stringValue, !moved.isEmpty {
                        found.append(moved)
                    }
                }
            }
            return found
        }

        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedKind = activityKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if normalizedTool == "filechange"
            || normalizedTool == "file_change"
            || normalizedKind == "filechange"
            || normalizedKind == "file_change" {
            return lines.filter(looksLikeFilePath)
        }
        if !lines.isEmpty, lines.allSatisfy(looksLikeFilePath) {
            return lines
        }
        if let first = lines.first, looksLikeFilePath(first) {
            return [first]
        }
        return []
    }

    private static func looksLikeFilePath(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.count <= 512 else { return false }
        if candidate.hasPrefix("{") || candidate.hasPrefix("[") || candidate.hasPrefix("@@") {
            return false
        }
        if candidate.hasPrefix("- ") || candidate.hasPrefix("+ ") {
            return false
        }
        if candidate.hasPrefix("http://") || candidate.hasPrefix("https://") {
            return false
        }
        if candidate.contains(": ") || candidate.contains(" = ") || candidate.contains(" -> ") {
            return false
        }
        if candidate.contains("/") || candidate.contains("\\") {
            return true
        }
        if let dot = candidate.lastIndex(of: "."), dot > candidate.startIndex {
            let ext = candidate[candidate.index(after: dot)...]
            return !ext.isEmpty && ext.count <= 16 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        return false
    }

    private static func assemble(
        from normalized: NormalizedConversation,
        configuration: ContextBundleConfiguration,
        additionalSections: [ContextBundleAdditionalSection]
    ) -> BuildOutput {
        let allNormalizedMessages = normalized.messages.map {
            SideChatContext.Message(role: $0.role, text: $0.text)
        }

        let preparedAdditional: [PreparedAdditionalSection] = additionalSections.enumerated().compactMap { index, section in
            let scrubbed = CredentialText.scrub(section.content).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !scrubbed.isEmpty else { return nil }
            let rendered = "## \(section.title)\n\(scrubbed)"
            return PreparedAdditionalSection(
                section: section,
                insertionIndex: index,
                resolvedOrder: section.placement.resolvedOrder,
                scrubbedBody: scrubbed,
                tokenCost: ContextBundleTokenEstimator.estimate(rendered) + 1
            )
        }

        if normalized.messages.isEmpty, normalized.changedFiles.isEmpty, preparedAdditional.isEmpty {
            let emptyManifest = ContextBundleManifest(
                tokenBudget: configuration.tokenBudget,
                estimatedTokens: 0,
                sourceItemCount: normalized.sourceItemCount,
                totalUserMessages: 0,
                includedUserMessages: 0,
                omittedUserMessages: 0,
                totalAgentReplies: 0,
                includedAgentReplies: 0,
                omittedAgentReplies: 0,
                shortUserMessagesWithAttachedContext: 0,
                totalChangedFiles: 0,
                includedChangedFiles: 0,
                omittedChangedFiles: 0,
                excludedReasoningCount: normalized.excludedReasoningCount,
                excludedToolCallCount: normalized.excludedToolCallCount,
                excludedPermissionCount: normalized.excludedPermissionCount,
                excludedOtherCount: normalized.excludedOtherCount,
                omittedAdditionalSectionIDs: [],
                omissions: buildPolicyExclusionRecords(normalized: normalized),
                sections: []
            )
            let emptyBundle = ContextBundle(
                renderedText: "",
                sections: [],
                changedFiles: [],
                manifest: emptyManifest
            )
            return BuildOutput(bundle: emptyBundle, includedMessages: [], allNormalizedMessages: [])
        }

        var initialUser: PreparedUserInstruction? = nil
        var followUpUsers: [PreparedUserInstruction] = []
        var agentIndices: [Int] = []
        var lastAgentText: String? = nil
        var userCounter = 0

        for (index, message) in normalized.messages.enumerated() {
            switch message.kind {
            case .user:
                userCounter += 1
                let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let isShort = !trimmed.isEmpty && trimmed.count <= configuration.shortUserMessageCharacterLimit
                let attached: String? = isShort
                    ? lastAgentText.flatMap {
                        lastParagraph(of: $0, maxCharacters: configuration.maxAttachedAgentExcerptCharacters)
                    }
                    : nil
                let isFirst = (initialUser == nil)
                let renderedBlock = formatUserInstruction(
                    userNumber: userCounter,
                    text: message.text,
                    attachedPrecedingParagraph: attached,
                    includeLabel: !isFirst
                )
                let prepared = PreparedUserInstruction(
                    messageIndex: index,
                    userNumber: userCounter,
                    itemKey: message.itemKey,
                    text: message.text,
                    attachedPrecedingParagraph: attached,
                    renderedBlock: renderedBlock,
                    tokenCost: ContextBundleTokenEstimator.estimate(renderedBlock) + 1
                )
                if isFirst {
                    initialUser = prepared
                } else {
                    followUpUsers.append(prepared)
                }

            case .agent:
                agentIndices.append(index)
                lastAgentText = message.text
            }
        }

        let recentFormattedMessages = normalized.messages.map { formatRecentMessage($0) }
        var recentPrefixTokens = Array(repeating: 0, count: recentFormattedMessages.count + 1)
        for i in 0..<recentFormattedMessages.count {
            recentPrefixTokens[i + 1] = recentPrefixTokens[i] + ContextBundleTokenEstimator.estimate(recentFormattedMessages[i]) + 1
        }

        let initialMessageIndex = initialUser?.messageIndex
        let recentStartIndexForKeptAgents: (Int, Bool) -> Int = { keptAgents, includeInitialUser in
            guard keptAgents > 0, !agentIndices.isEmpty else { return normalized.messages.count }
            let clamped = min(keptAgents, agentIndices.count)
            let firstAgentPos = agentIndices[agentIndices.count - clamped]
            let prevAgentPos = (agentIndices.count - clamped > 0) ? agentIndices[agentIndices.count - clamped - 1] : -1
            var start = firstAgentPos
            while start - 1 > prevAgentPos && normalized.messages[start - 1].isUser {
                if !includeInitialUser, let initialMessageIndex, start - 1 == initialMessageIndex {
                    break
                }
                start -= 1
            }
            return start
        }

        var followUpPrefixTokens = Array(repeating: 0, count: followUpUsers.count + 1)
        for i in 0..<followUpUsers.count {
            followUpPrefixTokens[i + 1] = followUpPrefixTokens[i] + followUpUsers[i].tokenCost
        }

        let fileLines = normalized.changedFiles.map { "- \($0)" }
        var filePrefixTokens = Array(repeating: 0, count: fileLines.count + 1)
        for i in 0..<fileLines.count {
            filePrefixTokens[i + 1] = filePrefixTokens[i] + ContextBundleTokenEstimator.estimate(fileLines[i]) + 1
        }

        let budget = configuration.tokenBudget
        let allAdditionalSet = Set(preparedAdditional.indices)
        let noteText = configuration.localArchiveSearchNote.trimmingCharacters(in: .whitespacesAndNewlines)

        let baseFramingOverhead: Int = {
            let headers = [
                "## \(ContextBundleSectionKind.initialRequest.defaultTitle)",
                "## \(ContextBundleSectionKind.userInstructionsAndDecisions.defaultTitle)",
                "## \(ContextBundleSectionKind.recentConversation.defaultTitle)",
                "## \(ContextBundleSectionKind.changedFiles.defaultTitle)",
                "## \(ContextBundleSectionKind.localArchiveSearchNote.defaultTitle)",
                noteText
            ].joined(separator: "\n\n")
            return ContextBundleTokenEstimator.estimate(headers) + 12
        }()

        func estimatePlanTokens(_ plan: LayoutPlan) -> Int {
            var total = baseFramingOverhead

            if let initial = initialUser {
                if plan.keepInitialRequest {
                    total += initial.tokenCost
                } else {
                    total += 16
                }
            } else {
                total += 8
            }

            let omittedFollowUps = followUpUsers.count - plan.keptFollowUpUserCount
            if omittedFollowUps > 0 {
                total += 22
            }
            if plan.keptFollowUpUserCount > 0 {
                let start = followUpUsers.count - plan.keptFollowUpUserCount
                total += followUpPrefixTokens[followUpUsers.count] - followUpPrefixTokens[start]
            } else if followUpUsers.isEmpty {
                total += 12
            }

            let omittedAgents = agentIndices.count - plan.keptAgentReplyCount
            if omittedAgents > 0 {
                total += 22
            }
            if plan.keptAgentReplyCount > 0 {
                let startIdx = recentStartIndexForKeptAgents(plan.keptAgentReplyCount, plan.keepInitialRequest)
                total += recentPrefixTokens[recentFormattedMessages.count] - recentPrefixTokens[startIdx]
            } else if agentIndices.isEmpty {
                total += 8
            }

            let omittedFiles = fileLines.count - plan.keptChangedFileCount
            if omittedFiles > 0 {
                total += 22
            }
            if plan.keptChangedFileCount > 0 {
                let start = fileLines.count - plan.keptChangedFileCount
                total += filePrefixTokens[fileLines.count] - filePrefixTokens[start]
            } else if fileLines.isEmpty {
                total += 4
            }

            for idx in plan.keptAdditionalIndices {
                total += preparedAdditional[idx].tokenCost
            }
            return total
        }

        func fitPlan(keepInitialRequest: Bool) -> LayoutPlan {
            var candidatePlan = LayoutPlan(
                keepInitialRequest: keepInitialRequest && initialUser != nil,
                keptFollowUpUserCount: followUpUsers.count,
                keptAgentReplyCount: agentIndices.count,
                keptChangedFileCount: fileLines.count,
                keptAdditionalIndices: allAdditionalSet
            )

            guard estimatePlanTokens(candidatePlan) > budget else {
                return candidatePlan
            }

            if !agentIndices.isEmpty {
                var low = 0
                var high = agentIndices.count
                while low < high {
                    let mid = (low + high + 1) / 2
                    var probe = candidatePlan
                    probe.keptAgentReplyCount = mid
                    if estimatePlanTokens(probe) <= budget {
                        low = mid
                    } else {
                        high = mid - 1
                    }
                }
                candidatePlan.keptAgentReplyCount = low
            }

            if estimatePlanTokens(candidatePlan) > budget, !followUpUsers.isEmpty {
                candidatePlan.keptAgentReplyCount = 0
                var low = 0
                var high = followUpUsers.count
                while low < high {
                    let mid = (low + high + 1) / 2
                    var probe = candidatePlan
                    probe.keptFollowUpUserCount = mid
                    if estimatePlanTokens(probe) <= budget {
                        low = mid
                    } else {
                        high = mid - 1
                    }
                }
                candidatePlan.keptFollowUpUserCount = low
            }

            if estimatePlanTokens(candidatePlan) > budget, !preparedAdditional.isEmpty {
                let evictionOrder = preparedAdditional.indices.sorted { lhs, rhs in
                    let a = preparedAdditional[lhs]
                    let b = preparedAdditional[rhs]
                    if a.section.priority != b.section.priority {
                        return a.section.priority < b.section.priority
                    }
                    return a.insertionIndex > b.insertionIndex
                }
                for idx in evictionOrder where estimatePlanTokens(candidatePlan) > budget {
                    candidatePlan.keptAdditionalIndices.remove(idx)
                }
            }

            if estimatePlanTokens(candidatePlan) > budget, !fileLines.isEmpty {
                var low = 0
                var high = fileLines.count
                while low < high {
                    let mid = (low + high + 1) / 2
                    var probe = candidatePlan
                    probe.keptChangedFileCount = mid
                    if estimatePlanTokens(probe) <= budget {
                        low = mid
                    } else {
                        high = mid - 1
                    }
                }
                candidatePlan.keptChangedFileCount = low
            }

            return candidatePlan
        }

        let minimalWithInitial = LayoutPlan(
            keepInitialRequest: initialUser != nil,
            keptFollowUpUserCount: 0,
            keptAgentReplyCount: 0,
            keptChangedFileCount: 0,
            keptAdditionalIndices: []
        )
        let initialFitsBudget = initialUser != nil && estimatePlanTokens(minimalWithInitial) <= budget
        var plan = fitPlan(keepInitialRequest: initialFitsBudget)

        func renderForPlan(_ currentPlan: LayoutPlan) -> (bundle: ContextBundle, includedMessages: [SideChatContext.Message]) {
            let keptFollowUps = currentPlan.keptFollowUpUserCount > 0
                ? Array(followUpUsers[(followUpUsers.count - currentPlan.keptFollowUpUserCount)...])
                : []
            let omittedFollowUpsCount = followUpUsers.count - keptFollowUps.count
            let omittedFollowUpSlice = followUpUsers.prefix(omittedFollowUpsCount)

            let omittedAgentsCount = agentIndices.count - currentPlan.keptAgentReplyCount
            let omittedAgentIndices = agentIndices.prefix(omittedAgentsCount)
            let recentStart = recentStartIndexForKeptAgents(currentPlan.keptAgentReplyCount, currentPlan.keepInitialRequest)
            let recentRange = recentStart..<normalized.messages.count

            let keptFiles = currentPlan.keptChangedFileCount > 0
                ? Array(normalized.changedFiles[(normalized.changedFiles.count - currentPlan.keptChangedFileCount)...])
                : []
            let omittedFilesCount = normalized.changedFiles.count - keptFiles.count

            let initialBody: String
            let initialIncludedCount: Int
            let initialOmittedCount: Int
            if let initial = initialUser {
                if currentPlan.keepInitialRequest {
                    initialBody = initial.renderedBlock
                    initialIncludedCount = 1
                    initialOmittedCount = 0
                } else {
                    initialBody = "[Initial request omitted to stay within the \(budget)-token budget.]"
                    initialIncludedCount = 0
                    initialOmittedCount = 1
                }
            } else {
                initialBody = "(No initial user request recorded.)"
                initialIncludedCount = 0
                initialOmittedCount = 0
            }

            let instructionsBody: String
            if followUpUsers.isEmpty {
                instructionsBody = "(No additional instructions beyond the initial request.)"
            } else {
                var parts: [String] = []
                if omittedFollowUpsCount > 0 {
                    let noun = omittedFollowUpsCount == 1 ? "message" : "messages"
                    parts.append("[Earlier person messages omitted: \(omittedFollowUpsCount) earlier person \(noun) omitted to stay within the \(budget)-token budget.]")
                }
                parts.append(contentsOf: keptFollowUps.map(\.renderedBlock))
                instructionsBody = parts.joined(separator: "\n\n")
            }

            let recentBody: String
            if agentIndices.isEmpty {
                recentBody = "(No agent replies yet.)"
            } else {
                var parts: [String] = []
                if omittedAgentsCount > 0 {
                    let noun = omittedAgentsCount == 1 ? "reply" : "replies"
                    parts.append("[Earlier agent replies omitted: \(omittedAgentsCount) earlier agent \(noun) omitted to stay within the \(budget)-token budget.]")
                }
                if currentPlan.keptAgentReplyCount > 0 {
                    parts.append(contentsOf: recentFormattedMessages[recentRange])
                }
                recentBody = parts.joined(separator: "\n\n")
            }

            let filesBody: String
            if normalized.changedFiles.isEmpty {
                filesBody = "(None)"
            } else {
                var parts: [String] = []
                if omittedFilesCount > 0 {
                    let noun = omittedFilesCount == 1 ? "path" : "paths"
                    parts.append("[Earlier changed files omitted: \(omittedFilesCount) earlier file \(noun) omitted to stay within the \(budget)-token budget.]")
                }
                parts.append(contentsOf: keptFiles.map { "- \($0)" })
                filesBody = parts.joined(separator: "\n")
            }

            let localNoteBody = noteText

            struct OrderedSectionDraft {
                let section: ContextBundleSection
                let insertionIndex: Int
            }

            func makeSection(
                id: String,
                kind: ContextBundleSectionKind,
                title: String,
                order: Int,
                body: String,
                includedItemCount: Int,
                omittedItemCount: Int
            ) -> ContextBundleSection {
                let fullText = "## \(title)\n\(body)"
                return ContextBundleSection(
                    id: id,
                    kind: kind,
                    title: title,
                    order: order,
                    body: body,
                    estimatedTokens: ContextBundleTokenEstimator.estimate(fullText),
                    includedItemCount: includedItemCount,
                    omittedItemCount: omittedItemCount
                )
            }

            var drafts: [OrderedSectionDraft] = [
                OrderedSectionDraft(
                    section: makeSection(
                        id: ContextBundleSectionKind.initialRequest.defaultID,
                        kind: .initialRequest,
                        title: ContextBundleSectionKind.initialRequest.defaultTitle,
                        order: ContextBundleSectionKind.initialRequest.defaultOrder,
                        body: initialBody,
                        includedItemCount: initialIncludedCount,
                        omittedItemCount: initialOmittedCount
                    ),
                    insertionIndex: -5
                ),
                OrderedSectionDraft(
                    section: makeSection(
                        id: ContextBundleSectionKind.userInstructionsAndDecisions.defaultID,
                        kind: .userInstructionsAndDecisions,
                        title: ContextBundleSectionKind.userInstructionsAndDecisions.defaultTitle,
                        order: ContextBundleSectionKind.userInstructionsAndDecisions.defaultOrder,
                        body: instructionsBody,
                        includedItemCount: keptFollowUps.count,
                        omittedItemCount: omittedFollowUpsCount
                    ),
                    insertionIndex: -4
                ),
                OrderedSectionDraft(
                    section: makeSection(
                        id: ContextBundleSectionKind.recentConversation.defaultID,
                        kind: .recentConversation,
                        title: ContextBundleSectionKind.recentConversation.defaultTitle,
                        order: ContextBundleSectionKind.recentConversation.defaultOrder,
                        body: recentBody,
                        includedItemCount: currentPlan.keptAgentReplyCount > 0 ? recentRange.count : 0,
                        omittedItemCount: omittedAgentsCount
                    ),
                    insertionIndex: -3
                ),
                OrderedSectionDraft(
                    section: makeSection(
                        id: ContextBundleSectionKind.changedFiles.defaultID,
                        kind: .changedFiles,
                        title: ContextBundleSectionKind.changedFiles.defaultTitle,
                        order: ContextBundleSectionKind.changedFiles.defaultOrder,
                        body: filesBody,
                        includedItemCount: keptFiles.count,
                        omittedItemCount: omittedFilesCount
                    ),
                    insertionIndex: -2
                ),
                OrderedSectionDraft(
                    section: makeSection(
                        id: ContextBundleSectionKind.localArchiveSearchNote.defaultID,
                        kind: .localArchiveSearchNote,
                        title: ContextBundleSectionKind.localArchiveSearchNote.defaultTitle,
                        order: ContextBundleSectionKind.localArchiveSearchNote.defaultOrder,
                        body: localNoteBody,
                        includedItemCount: 1,
                        omittedItemCount: 0
                    ),
                    insertionIndex: -1
                )
            ]

            var omittedAdditionalIDs: [String] = []
            for idx in preparedAdditional.indices {
                let item = preparedAdditional[idx]
                if currentPlan.keptAdditionalIndices.contains(idx) {
                    drafts.append(OrderedSectionDraft(
                        section: makeSection(
                            id: item.section.id,
                            kind: .custom,
                            title: item.section.title,
                            order: item.resolvedOrder,
                            body: item.scrubbedBody,
                            includedItemCount: item.section.itemCount,
                            omittedItemCount: 0
                        ),
                        insertionIndex: item.insertionIndex
                    ))
                } else {
                    omittedAdditionalIDs.append(item.section.id)
                }
            }

            drafts.sort { lhs, rhs in
                if lhs.section.order != rhs.section.order { return lhs.section.order < rhs.section.order }
                if lhs.insertionIndex != rhs.insertionIndex { return lhs.insertionIndex < rhs.insertionIndex }
                return lhs.section.id < rhs.section.id
            }

            let sections = drafts.map(\.section)
            let renderedText = sections
                .map { "## \($0.title)\n\($0.body)" }
                .joined(separator: "\n\n")
            let totalEstimatedTokens = ContextBundleTokenEstimator.estimate(renderedText)

            struct OrderedManifestDraft {
                let manifest: ContextBundleSectionManifest
                let insertionIndex: Int
            }

            var manifestDrafts = drafts.map { draft in
                OrderedManifestDraft(
                    manifest: ContextBundleSectionManifest(
                        id: draft.section.id,
                        kind: draft.section.kind,
                        title: draft.section.title,
                        order: draft.section.order,
                        includedItemCount: draft.section.includedItemCount,
                        omittedItemCount: draft.section.omittedItemCount,
                        estimatedTokens: draft.section.estimatedTokens,
                        isPresent: true
                    ),
                    insertionIndex: draft.insertionIndex
                )
            }
            for idx in preparedAdditional.indices where !currentPlan.keptAdditionalIndices.contains(idx) {
                let item = preparedAdditional[idx]
                manifestDrafts.append(OrderedManifestDraft(
                    manifest: ContextBundleSectionManifest(
                        id: item.section.id,
                        kind: .custom,
                        title: item.section.title,
                        order: item.resolvedOrder,
                        includedItemCount: 0,
                        omittedItemCount: item.section.itemCount,
                        estimatedTokens: 0,
                        isPresent: false
                    ),
                    insertionIndex: item.insertionIndex
                ))
            }
            manifestDrafts.sort { lhs, rhs in
                if lhs.manifest.order != rhs.manifest.order { return lhs.manifest.order < rhs.manifest.order }
                if lhs.insertionIndex != rhs.insertionIndex { return lhs.insertionIndex < rhs.insertionIndex }
                return lhs.manifest.id < rhs.manifest.id
            }
            let sectionManifests = manifestDrafts.map(\.manifest)

            var omissions: [ContextBundleOmissionRecord] = []
            if omittedAgentsCount > 0 {
                omissions.append(ContextBundleOmissionRecord(
                    category: .agentReplies,
                    count: omittedAgentsCount,
                    reason: "token_budget",
                    firstOmittedItemKey: omittedAgentIndices.first.map { normalized.messages[$0].itemKey },
                    lastOmittedItemKey: omittedAgentIndices.last.map { normalized.messages[$0].itemKey }
                ))
            }
            if omittedFollowUpsCount > 0 {
                omissions.append(ContextBundleOmissionRecord(
                    category: .userMessages,
                    count: omittedFollowUpsCount,
                    reason: "token_budget",
                    firstOmittedItemKey: omittedFollowUpSlice.first?.itemKey,
                    lastOmittedItemKey: omittedFollowUpSlice.last?.itemKey
                ))
            }
            if initialOmittedCount > 0, let initial = initialUser {
                omissions.append(ContextBundleOmissionRecord(
                    category: .initialRequest,
                    count: 1,
                    reason: "token_budget",
                    firstOmittedItemKey: initial.itemKey,
                    lastOmittedItemKey: initial.itemKey
                ))
            }
            if omittedFilesCount > 0 {
                omissions.append(ContextBundleOmissionRecord(
                    category: .changedFiles,
                    count: omittedFilesCount,
                    reason: "token_budget"
                ))
            }
            if !omittedAdditionalIDs.isEmpty {
                omissions.append(ContextBundleOmissionRecord(
                    category: .additionalSection,
                    count: omittedAdditionalIDs.count,
                    reason: "token_budget"
                ))
            }
            omissions.append(contentsOf: buildPolicyExclusionRecords(normalized: normalized))

            let totalUsers = (initialUser != nil ? 1 : 0) + followUpUsers.count
            let includedUsers = initialIncludedCount + keptFollowUps.count
            let omittedUsers = totalUsers - includedUsers
            let shortWithContext =
                (currentPlan.keepInitialRequest && initialUser?.attachedPrecedingParagraph != nil ? 1 : 0)
                + keptFollowUps.count { $0.attachedPrecedingParagraph != nil }

            let manifest = ContextBundleManifest(
                tokenBudget: budget,
                estimatedTokens: totalEstimatedTokens,
                sourceItemCount: normalized.sourceItemCount,
                totalUserMessages: totalUsers,
                includedUserMessages: includedUsers,
                omittedUserMessages: omittedUsers,
                totalAgentReplies: agentIndices.count,
                includedAgentReplies: currentPlan.keptAgentReplyCount,
                omittedAgentReplies: omittedAgentsCount,
                shortUserMessagesWithAttachedContext: shortWithContext,
                totalChangedFiles: normalized.changedFiles.count,
                includedChangedFiles: keptFiles.count,
                omittedChangedFiles: omittedFilesCount,
                excludedReasoningCount: normalized.excludedReasoningCount,
                excludedToolCallCount: normalized.excludedToolCallCount,
                excludedPermissionCount: normalized.excludedPermissionCount,
                excludedOtherCount: normalized.excludedOtherCount,
                omittedAdditionalSectionIDs: omittedAdditionalIDs,
                omissions: omissions,
                sections: sectionManifests
            )

            var includedMessageIndices = Set<Int>()
            if currentPlan.keepInitialRequest, let initial = initialUser {
                includedMessageIndices.insert(initial.messageIndex)
            }
            for item in keptFollowUps {
                includedMessageIndices.insert(item.messageIndex)
            }
            if currentPlan.keptAgentReplyCount > 0 {
                for idx in recentRange {
                    includedMessageIndices.insert(idx)
                }
            }
            let includedMessages = includedMessageIndices.sorted().map { idx in
                SideChatContext.Message(role: normalized.messages[idx].role, text: normalized.messages[idx].text)
            }

            let bundle = ContextBundle(
                renderedText: renderedText,
                sections: sections,
                changedFiles: keptFiles,
                manifest: manifest
            )
            return (bundle, includedMessages)
        }

        var result = renderForPlan(plan)
        while result.bundle.manifest.estimatedTokens > budget {
            if plan.keptAgentReplyCount > 0 {
                plan.keptAgentReplyCount -= 1
            } else if plan.keptFollowUpUserCount > 0 {
                plan.keptFollowUpUserCount -= 1
            } else if !plan.keptAdditionalIndices.isEmpty {
                let candidate = plan.keptAdditionalIndices.min { lhs, rhs in
                    let a = preparedAdditional[lhs]
                    let b = preparedAdditional[rhs]
                    if a.section.priority != b.section.priority {
                        return a.section.priority < b.section.priority
                    }
                    return a.insertionIndex > b.insertionIndex
                }
                if let candidate {
                    plan.keptAdditionalIndices.remove(candidate)
                } else {
                    break
                }
            } else if plan.keptChangedFileCount > 0 {
                plan.keptChangedFileCount -= 1
            } else if plan.keepInitialRequest {
                plan = fitPlan(keepInitialRequest: false)
            } else {
                break
            }
            result = renderForPlan(plan)
        }

        return BuildOutput(
            bundle: result.bundle,
            includedMessages: result.includedMessages,
            allNormalizedMessages: allNormalizedMessages
        )
    }

    private static func buildPolicyExclusionRecords(normalized: NormalizedConversation) -> [ContextBundleOmissionRecord] {
        var records: [ContextBundleOmissionRecord] = []
        if normalized.excludedReasoningCount > 0 {
            records.append(ContextBundleOmissionRecord(
                category: .reasoning,
                count: normalized.excludedReasoningCount,
                reason: "excluded_by_policy"
            ))
        }
        if normalized.excludedToolCallCount > 0 {
            records.append(ContextBundleOmissionRecord(
                category: .toolOutputs,
                count: normalized.excludedToolCallCount,
                reason: "excluded_by_policy"
            ))
        }
        if normalized.excludedPermissionCount > 0 {
            records.append(ContextBundleOmissionRecord(
                category: .permissions,
                count: normalized.excludedPermissionCount,
                reason: "excluded_by_policy"
            ))
        }
        if normalized.excludedOtherCount > 0 {
            records.append(ContextBundleOmissionRecord(
                category: .systemEvents,
                count: normalized.excludedOtherCount,
                reason: "excluded_by_policy"
            ))
        }
        return records
    }

    private static func formatUserInstruction(
        userNumber: Int,
        text: String,
        attachedPrecedingParagraph: String?,
        includeLabel: Bool
    ) -> String {
        var lines: [String] = []
        if includeLabel {
            lines.append("[User #\(userNumber)]")
        }
        if let paragraph = attachedPrecedingParagraph {
            lines.append("> Preceding agent reply:")
            for line in paragraph.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append(line.isEmpty ? ">" : "> \(line)")
            }
        }
        lines.append(text)
        return lines.joined(separator: "\n")
    }

    private static func formatRecentMessage(_ message: NormalizedMessage) -> String {
        switch message.kind {
        case .user:
            return "**User:**\n\(message.text)"
        case let .agent(role):
            let label = role == "assistant-plan" ? "**Assistant (Plan):**" : "**Assistant:**"
            return "\(label)\n\(message.text)"
        }
    }
}
