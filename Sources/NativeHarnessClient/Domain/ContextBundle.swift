import Foundation
import YardletAgentTools
import YardletRemote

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
    static let essentialPriority = 100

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
        "Older conversation history and any omitted details remain stored in Yardlet's local conversation archive."
    static let yardletToolsSearchNote =
        "To find an omitted instruction, decision or detail, call the read_task tool with task_id \"self\" and a query."

    let tokenBudget: Int
    let maxTokenBudget: Int
    let lastAgentReplyTokenLimit: Int
    let shortUserMessageCharacterLimit: Int
    let maxAttachedAgentExcerptCharacters: Int
    let localArchiveSearchNote: String
    let hasYardletTools: Bool

    static let `default` = ContextBundleConfiguration()

    init(
        tokenBudget: Int = Self.defaultTokenBudget,
        maxTokenBudget: Int? = nil,
        lastAgentReplyTokenLimit: Int? = nil,
        shortUserMessageCharacterLimit: Int = Self.defaultShortUserMessageCharacterLimit,
        maxAttachedAgentExcerptCharacters: Int = Self.defaultMaxAttachedAgentExcerptCharacters,
        localArchiveSearchNote: String = Self.defaultLocalArchiveSearchNote,
        hasYardletTools: Bool = false
    ) {
        let budget = max(0, tokenBudget)
        self.tokenBudget = budget
        self.maxTokenBudget = max(budget, maxTokenBudget ?? budget * 2)
        self.lastAgentReplyTokenLimit = max(1, lastAgentReplyTokenLimit ?? budget / 4)
        self.shortUserMessageCharacterLimit = max(0, shortUserMessageCharacterLimit)
        self.maxAttachedAgentExcerptCharacters = max(0, maxAttachedAgentExcerptCharacters)
        self.localArchiveSearchNote = localArchiveSearchNote
        self.hasYardletTools = hasYardletTools
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tokenBudget: try container.decode(Int.self, forKey: .tokenBudget),
            maxTokenBudget: try container.decodeIfPresent(Int.self, forKey: .maxTokenBudget),
            lastAgentReplyTokenLimit: try container.decodeIfPresent(Int.self, forKey: .lastAgentReplyTokenLimit),
            shortUserMessageCharacterLimit: try container.decode(Int.self, forKey: .shortUserMessageCharacterLimit),
            maxAttachedAgentExcerptCharacters: try container.decode(Int.self, forKey: .maxAttachedAgentExcerptCharacters),
            localArchiveSearchNote: try container.decode(String.self, forKey: .localArchiveSearchNote),
            hasYardletTools: try container.decodeIfPresent(Bool.self, forKey: .hasYardletTools) ?? false
        )
    }

    var historyNote: String {
        let base = localArchiveSearchNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasYardletTools else { return base }
        return [base, Self.yardletToolsSearchNote].filter { !$0.isEmpty }.joined(separator: " ")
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
        case intermediateAgentReplies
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

    let excludedIntermediateAgentReplyCount: Int
    let excludedReasoningCount: Int
    let excludedToolCallCount: Int
    let excludedPermissionCount: Int
    let excludedOtherCount: Int

    let omittedAdditionalSectionIDs: [String]
    let omissions: [ContextBundleOmissionRecord]
    let sections: [ContextBundleSectionManifest]

    init(
        tokenBudget: Int,
        estimatedTokens: Int,
        sourceItemCount: Int,
        totalUserMessages: Int,
        includedUserMessages: Int,
        omittedUserMessages: Int,
        totalAgentReplies: Int,
        includedAgentReplies: Int,
        omittedAgentReplies: Int,
        shortUserMessagesWithAttachedContext: Int,
        totalChangedFiles: Int,
        includedChangedFiles: Int,
        omittedChangedFiles: Int,
        excludedIntermediateAgentReplyCount: Int = 0,
        excludedReasoningCount: Int,
        excludedToolCallCount: Int,
        excludedPermissionCount: Int,
        excludedOtherCount: Int,
        omittedAdditionalSectionIDs: [String],
        omissions: [ContextBundleOmissionRecord],
        sections: [ContextBundleSectionManifest]
    ) {
        self.tokenBudget = tokenBudget
        self.estimatedTokens = estimatedTokens
        self.sourceItemCount = sourceItemCount
        self.totalUserMessages = totalUserMessages
        self.includedUserMessages = includedUserMessages
        self.omittedUserMessages = omittedUserMessages
        self.totalAgentReplies = totalAgentReplies
        self.includedAgentReplies = includedAgentReplies
        self.omittedAgentReplies = omittedAgentReplies
        self.shortUserMessagesWithAttachedContext = shortUserMessagesWithAttachedContext
        self.totalChangedFiles = totalChangedFiles
        self.includedChangedFiles = includedChangedFiles
        self.omittedChangedFiles = omittedChangedFiles
        self.excludedIntermediateAgentReplyCount = excludedIntermediateAgentReplyCount
        self.excludedReasoningCount = excludedReasoningCount
        self.excludedToolCallCount = excludedToolCallCount
        self.excludedPermissionCount = excludedPermissionCount
        self.excludedOtherCount = excludedOtherCount
        self.omittedAdditionalSectionIDs = omittedAdditionalSectionIDs
        self.omissions = omissions
        self.sections = sections
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tokenBudget = try container.decode(Int.self, forKey: .tokenBudget)
        estimatedTokens = try container.decode(Int.self, forKey: .estimatedTokens)
        sourceItemCount = try container.decode(Int.self, forKey: .sourceItemCount)
        totalUserMessages = try container.decode(Int.self, forKey: .totalUserMessages)
        includedUserMessages = try container.decode(Int.self, forKey: .includedUserMessages)
        omittedUserMessages = try container.decode(Int.self, forKey: .omittedUserMessages)
        totalAgentReplies = try container.decode(Int.self, forKey: .totalAgentReplies)
        includedAgentReplies = try container.decode(Int.self, forKey: .includedAgentReplies)
        omittedAgentReplies = try container.decode(Int.self, forKey: .omittedAgentReplies)
        shortUserMessagesWithAttachedContext = try container.decode(Int.self, forKey: .shortUserMessagesWithAttachedContext)
        totalChangedFiles = try container.decode(Int.self, forKey: .totalChangedFiles)
        includedChangedFiles = try container.decode(Int.self, forKey: .includedChangedFiles)
        omittedChangedFiles = try container.decode(Int.self, forKey: .omittedChangedFiles)
        excludedIntermediateAgentReplyCount =
            try container.decodeIfPresent(Int.self, forKey: .excludedIntermediateAgentReplyCount) ?? 0
        excludedReasoningCount = try container.decode(Int.self, forKey: .excludedReasoningCount)
        excludedToolCallCount = try container.decode(Int.self, forKey: .excludedToolCallCount)
        excludedPermissionCount = try container.decode(Int.self, forKey: .excludedPermissionCount)
        excludedOtherCount = try container.decode(Int.self, forKey: .excludedOtherCount)
        omittedAdditionalSectionIDs = try container.decode([String].self, forKey: .omittedAdditionalSectionIDs)
        omissions = try container.decode([ContextBundleOmissionRecord].self, forKey: .omissions)
        sections = try container.decode([ContextBundleSectionManifest].self, forKey: .sections)
    }

    var hasOmissions: Bool {
        omittedUserMessages > 0
            || omittedAgentReplies > 0
            || omittedChangedFiles > 0
            || !omittedAdditionalSectionIDs.isEmpty
            || omissions.contains { $0.category == .initialRequest }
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
            case person
            case quotedPerson(senderName: String?, isAnswer: Bool)
            case delegatedParent(senderID: String, senderName: String?)
            case taskReport(senderName: String?)
            case externalAgent(senderName: String?)
            case scheduledTask(name: String?)
            case taskNotification(status: String?)
            case agent(role: String)
        }

        let itemKey: String
        let kind: Kind
        let text: String
        let sideChatRole: String
        let sideChatText: String
        let turnIndex: Int
        let precedingAgentTextForShortReply: String?
        let sourceMessageIndex: Int?
    }

    private struct NormalizedConversation {
        var sourceItemCount: Int = 0
        var messages: [NormalizedMessage] = []
        var changedFiles: [String] = []
        var seenChangedFiles: Set<String> = []
        var excludedIntermediateAgentReplyCount: Int = 0
        var firstExcludedIntermediateKey: String? = nil
        var lastExcludedIntermediateKey: String? = nil
        var excludedReasoningCount: Int = 0
        var excludedToolCallCount: Int = 0
        var excludedPermissionCount: Int = 0
        var excludedOtherCount: Int = 0

        mutating func addChangedFile(_ rawPath: String) {
            let trimmed = CredentialText.scrub(rawPath).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let path = ContextBundleBuilder.lexicallyNormalizedPath(trimmed)
            let key = PathRules.current.key(WorkspaceFileLocation.onDrive(path, from: nil))
            guard seenChangedFiles.insert(key).inserted else { return }
            changedFiles.append(path)
        }

        mutating func addChangedFiles(_ paths: [String]) {
            for path in paths {
                addChangedFile(path)
            }
        }
    }

    private struct PreparedInitialRequest {
        let messageIndex: Int
        let itemKey: String
        let isDirectPerson: Bool
        let renderedBlock: String
        let tokenCost: Int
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

    private struct RecentTimelineEntry {
        let normalizedIndex: Int
        let isDirectPerson: Bool
        let isInitialDirectPerson: Bool
        let formatted: String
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
        var truncateLastAgentReply = false
        var compactRecent = false
        var ceiling: Int
        var keepsFileReserve = false
    }

    private enum AssemblyMode {
        case full
        case delta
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
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        buildDetailed(
            from: archiveItems,
            additionalChangedFiles: additionalChangedFiles,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func build(
        fromArchiveStore store: any ConversationArchiveStore,
        taskID: UUID,
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) async throws -> ContextBundle {
        let items = try await store.loadItems(for: taskID)
        return build(
            from: items,
            additionalChangedFiles: additionalChangedFiles,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func build(
        from entries: [TranscriptEntry],
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        buildDetailed(
            from: entries,
            additionalChangedFiles: additionalChangedFiles,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func build(
        from state: CodexTaskState,
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        let normalized = normalizeCodexTaskState(state)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func build(
        fromLegacyMessages messages: [SideChatContext.Message],
        changedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> ContextBundle {
        var normalized = normalizeLegacyMessages(messages)
        normalized.addChangedFiles(changedFiles)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        ).bundle
    }

    static func buildDetailed(
        from entries: [TranscriptEntry],
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> BuildOutput {
        var normalized = normalizeTranscriptEntries(entries)
        normalized.addChangedFiles(additionalChangedFiles)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func buildDetailed(
        from archiveItems: [ConversationArchiveItem],
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default,
        additionalSections: [ContextBundleAdditionalSection] = []
    ) -> BuildOutput {
        let active = activeArchiveItems(from: archiveItems)
        var normalized = normalizeArchiveItems(active, rawCount: archiveItems.count)
        normalized.addChangedFiles(additionalChangedFiles)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: additionalSections
        )
    }

    static func buildDelta(
        from archiveItems: [ConversationArchiveItem],
        afterSequence boundarySequence: Int64,
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default
    ) -> ContextBundle {
        let active = activeArchiveItems(from: archiveItems)
        var firstSequenceByKey: [String: Int64] = [:]
        for item in archiveItems where item.kind != .revision {
            firstSequenceByKey[item.itemKey] = min(firstSequenceByKey[item.itemKey] ?? item.sequence, item.sequence)
        }
        let splitIndex = (active.lastIndex {
            (firstSequenceByKey[$0.itemKey] ?? $0.sequence) <= boundarySequence
        } ?? -1) + 1
        let delta = Array(active[splitIndex...])
        let seed = lastAgentText(in: Array(active[..<splitIndex]))
        var normalized = normalizeArchiveItems(delta, rawCount: delta.count, seedAgentText: seed)
        normalized.addChangedFiles(additionalChangedFiles)
        return assemble(
            from: normalized,
            configuration: configuration,
            additionalSections: [],
            mode: .delta
        ).bundle
    }

    static func buildDelta(
        fromArchiveStore store: any ConversationArchiveStore,
        taskID: UUID,
        afterSequence boundarySequence: Int64,
        additionalChangedFiles: [String] = [],
        configuration: ContextBundleConfiguration = .default
    ) async throws -> ContextBundle {
        let items = try await store.loadItems(for: taskID)
        return buildDelta(
            from: items,
            afterSequence: boundarySequence,
            additionalChangedFiles: additionalChangedFiles,
            configuration: configuration
        )
    }

    static func lexicallyNormalizedPath(_ path: String) -> String {
        let separator: Character = path.contains("\\") && !path.contains("/") ? "\\" : "/"
        let separatorText = String(separator)
        let leading = path.hasPrefix(separatorText + separatorText) && (separator == "\\" || PathRules.current.isWindows)
            ? separatorText + separatorText
            : (path.hasPrefix(separatorText) ? separatorText : "")
        var parts: [Substring] = []
        for component in path.split(separator: separator, omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if let last = parts.last, last != "..", !(parts.count == 1 && last.hasSuffix(":")) {
                    parts.removeLast()
                    continue
                }
                if !leading.isEmpty || parts.first?.hasSuffix(":") == true { continue }
            }
            parts.append(component)
        }
        let joined = parts.joined(separator: separatorText)
        if joined.isEmpty { return leading.isEmpty ? "." : leading }
        return leading + joined
    }

    private static func lastAgentText(in items: [ConversationArchiveItem]) -> String? {
        for item in items.reversed() where item.kind == .assistantMessage || item.kind == .plan {
            let scrubbed = CredentialText.scrub(item.payload.text ?? "")
            if !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return scrubbed
            }
        }
        return nil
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

    static func activeArchiveItems(from items: [ConversationArchiveItem]) -> [ConversationArchiveItem] {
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

    private static func normalizeCodexTaskState(_ state: CodexTaskState) -> NormalizedConversation {
        guard let thread = state.thread else {
            return NormalizedConversation(sourceItemCount: 0)
        }
        let syntheticTaskID = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()
        var result = NormalizedConversation(sourceItemCount: 0)
        var rawMessages: [NormalizedMessage] = []
        var lastAgentOrReportText: String? = nil
        var sequence: Int64 = 0
        var position = 0
        var lastTurnIndex: Int? = nil
        var lastTurnUnfinished = false

        for (turnIdx, turn) in thread.turns.enumerated() {
            var singleTurnState = CodexTaskState.empty
            singleTurnState.thread = CodexThreadState(
                id: thread.id,
                preview: thread.preview,
                status: thread.status,
                turns: [turn],
                raw: thread.raw
            )
            let records = ConversationArchiveProjection.records(from: singleTurnState)
            var turnHasUnfinishedItem = false
            var turnCompactionOpen = false

            for record in records {
                sequence += 1
                let item = ConversationArchiveItem(
                    sequence: sequence,
                    taskID: syntheticTaskID,
                    itemKey: record.itemKey,
                    version: 1,
                    orderKey: Double(sequence),
                    position: position,
                    kind: record.kind,
                    timestamp: record.timestamp,
                    isFinal: record.isFinal,
                    payload: record.payload
                )
                position += 1
                result.sourceItemCount += 1
                updateArchiveTurnUnfinishedFlags(
                    for: item,
                    hasUnfinished: &turnHasUnfinishedItem,
                    compactionOpen: &turnCompactionOpen
                )
                appendNormalizedArchiveItem(
                    item,
                    turnIndex: turnIdx,
                    into: &result,
                    rawMessages: &rawMessages,
                    lastAgentOrReportText: &lastAgentOrReportText
                )
            }

            lastTurnIndex = turnIdx
            lastTurnUnfinished = (turn.status == .inProgress) || turnHasUnfinishedItem || turnCompactionOpen
        }

        let unfinishedTurnIndex = lastTurnUnfinished ? lastTurnIndex : nil
        applyCollapsedMessages(
            rawMessages,
            unfinishedTurnIndex: unfinishedTurnIndex,
            into: &result
        )
        return result
    }

    private static func normalizeArchiveItems(
        _ items: [ConversationArchiveItem],
        rawCount: Int,
        seedAgentText: String? = nil
    ) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: rawCount)
        var rawMessages: [NormalizedMessage] = []
        var lastAgentOrReportText: String? = seedAgentText
        var currentTurnIndex = 0
        var hasStartedAnyTurn = false
        var turnHasUnfinished: [Int: Bool] = [:]
        var turnCompactionOpen: [Int: Bool] = [:]

        for item in items {
            let opensTurn = item.kind == .userMessage && item.payload.metadata?["joinsRunningTurn"] != "true"
            if opensTurn {
                if hasStartedAnyTurn {
                    currentTurnIndex += 1
                } else {
                    hasStartedAnyTurn = true
                }
            } else if !hasStartedAnyTurn {
                hasStartedAnyTurn = true
            }

            var hasUnfinished = turnHasUnfinished[currentTurnIndex] ?? false
            var compactionOpen = turnCompactionOpen[currentTurnIndex] ?? false
            updateArchiveTurnUnfinishedFlags(
                for: item,
                hasUnfinished: &hasUnfinished,
                compactionOpen: &compactionOpen
            )
            turnHasUnfinished[currentTurnIndex] = hasUnfinished
            turnCompactionOpen[currentTurnIndex] = compactionOpen

            appendNormalizedArchiveItem(
                item,
                turnIndex: currentTurnIndex,
                into: &result,
                rawMessages: &rawMessages,
                lastAgentOrReportText: &lastAgentOrReportText
            )
        }

        let lastTurnUnfinished = hasStartedAnyTurn
            && ((turnHasUnfinished[currentTurnIndex] ?? false) || (turnCompactionOpen[currentTurnIndex] ?? false))
        let unfinishedTurnIndex = lastTurnUnfinished ? currentTurnIndex : nil
        applyCollapsedMessages(
            rawMessages,
            unfinishedTurnIndex: unfinishedTurnIndex,
            into: &result
        )
        return result
    }

    private static func updateArchiveTurnUnfinishedFlags(
        for item: ConversationArchiveItem,
        hasUnfinished: inout Bool,
        compactionOpen: inout Bool
    ) {
        if item.kind == .compaction {
            let phase = item.payload.metadata?["phase"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !item.isFinal || phase == "started" {
                compactionOpen = true
            } else {
                compactionOpen = false
            }
            return
        }
        if !item.isFinal {
            hasUnfinished = true
            return
        }
        if item.kind == .toolCall,
           let status = item.payload.toolCall?.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           status == "running" || status == "inprogress" || status == "in_progress" {
            hasUnfinished = true
            return
        }
        if item.kind == .permission,
           item.payload.metadata?["state"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "pending" {
            hasUnfinished = true
        }
    }

    private static func appendNormalizedArchiveItem(
        _ item: ConversationArchiveItem,
        turnIndex: Int,
        into result: inout NormalizedConversation,
        rawMessages: inout [NormalizedMessage],
        lastAgentOrReportText: inout String?
    ) {
        switch item.kind {
        case .userMessage:
            let rawText = item.payload.text ?? ""
            let origin = item.payload.metadata?["origin"].flatMap(TranscriptRequestOrigin.init(rawValue:))
            let attachmentNames = (item.payload.attachments ?? []).compactMap { attachment -> String? in
                let candidate = attachment.programLocation ?? attachment.name
                guard let candidate, !candidate.isEmpty else { return nil }
                return CredentialText.scrub(candidate)
            }
            appendClassifiedUserInput(
                rawText: rawText,
                origin: origin,
                attachmentNames: attachmentNames,
                itemKey: item.itemKey,
                turnIndex: turnIndex,
                into: &result,
                rawMessages: &rawMessages,
                lastAgentOrReportText: &lastAgentOrReportText
            )

        case .assistantMessage:
            let scrubbed = CredentialText.scrub(item.payload.text ?? "")
            guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            rawMessages.append(NormalizedMessage(
                itemKey: item.itemKey,
                kind: .agent(role: "assistant"),
                text: scrubbed,
                sideChatRole: "assistant",
                sideChatText: scrubbed,
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = scrubbed

        case .plan:
            let scrubbed = CredentialText.scrub(item.payload.text ?? "")
            guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            rawMessages.append(NormalizedMessage(
                itemKey: item.itemKey,
                kind: .agent(role: "assistant-plan"),
                text: scrubbed,
                sideChatRole: "assistant-plan",
                sideChatText: scrubbed,
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = scrubbed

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

    private static func normalizeTranscriptEntries(_ entries: [TranscriptEntry]) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: entries.count)
        var rawMessages: [NormalizedMessage] = []
        var lastAgentOrReportText: String? = nil
        var currentTurnIndex = 0
        var hasStartedAnyTurn = false
        var turnHasUnfinished: [Int: Bool] = [:]
        var turnCompactionOpen: [Int: Bool] = [:]

        for entry in entries {
            if entry.opensTurn {
                if hasStartedAnyTurn {
                    currentTurnIndex += 1
                } else {
                    hasStartedAnyTurn = true
                }
            } else if !hasStartedAnyTurn {
                hasStartedAnyTurn = true
            }

            let key = entry.id.uuidString
            switch entry.content {
            case let .user(text, images):
                let names = (images ?? []).map { CredentialText.scrub($0.name ?? "Image") }
                appendClassifiedUserInput(
                    rawText: text,
                    origin: entry.origin,
                    attachmentNames: names,
                    itemKey: key,
                    turnIndex: currentTurnIndex,
                    into: &result,
                    rawMessages: &rawMessages,
                    lastAgentOrReportText: &lastAgentOrReportText
                )

            case let .assistant(text, isStreaming):
                if isStreaming {
                    turnHasUnfinished[currentTurnIndex] = true
                }
                let scrubbed = CredentialText.scrub(text)
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rawMessages.append(NormalizedMessage(
                    itemKey: key,
                    kind: .agent(role: "assistant"),
                    text: scrubbed,
                    sideChatRole: "assistant",
                    sideChatText: scrubbed,
                    turnIndex: currentTurnIndex,
                    precedingAgentTextForShortReply: nil,
                    sourceMessageIndex: nil
                ))
                lastAgentOrReportText = scrubbed

            case let .plan(text):
                let scrubbed = CredentialText.scrub(text)
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rawMessages.append(NormalizedMessage(
                    itemKey: key,
                    kind: .agent(role: "assistant-plan"),
                    text: scrubbed,
                    sideChatRole: "assistant-plan",
                    sideChatText: scrubbed,
                    turnIndex: currentTurnIndex,
                    precedingAgentTextForShortReply: nil,
                    sourceMessageIndex: nil
                ))
                lastAgentOrReportText = scrubbed

            case let .activity(activity, state):
                if state == .running {
                    turnHasUnfinished[currentTurnIndex] = true
                }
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

            case let .reasoning(_, isStreaming):
                if isStreaming {
                    turnHasUnfinished[currentTurnIndex] = true
                }
                result.excludedReasoningCount += 1

            case let .permission(_, state):
                if state == .pending {
                    turnHasUnfinished[currentTurnIndex] = true
                }
                result.excludedPermissionCount += 1

            case let .compaction(compaction):
                turnCompactionOpen[currentTurnIndex] = compaction.phase == .started
                result.excludedOtherCount += 1

            case .error, .usageLimit:
                result.excludedOtherCount += 1
            }
        }

        let lastTurnUnfinished = hasStartedAnyTurn
            && ((turnHasUnfinished[currentTurnIndex] ?? false) || (turnCompactionOpen[currentTurnIndex] ?? false))
        let unfinishedTurnIndex = lastTurnUnfinished ? currentTurnIndex : nil
        applyCollapsedMessages(
            rawMessages,
            unfinishedTurnIndex: unfinishedTurnIndex,
            into: &result
        )
        return result
    }

    private static func normalizeLegacyMessages(_ messages: [SideChatContext.Message]) -> NormalizedConversation {
        var result = NormalizedConversation(sourceItemCount: messages.count)
        var rawMessages: [NormalizedMessage] = []
        var lastAgentOrReportText: String? = nil
        var currentTurnIndex = 0
        var hasStartedAnyTurn = false

        for (index, message) in messages.enumerated() {
            let key = "legacy-\(index)"
            switch message.role {
            case "user":
                if hasStartedAnyTurn {
                    currentTurnIndex += 1
                } else {
                    hasStartedAnyTurn = true
                }
                appendClassifiedUserInput(
                    rawText: message.text,
                    origin: nil,
                    attachmentNames: [],
                    itemKey: key,
                    turnIndex: currentTurnIndex,
                    into: &result,
                    rawMessages: &rawMessages,
                    lastAgentOrReportText: &lastAgentOrReportText
                )

            case "assistant", "assistant-plan":
                if !hasStartedAnyTurn {
                    hasStartedAnyTurn = true
                }
                let scrubbed = CredentialText.scrub(message.text)
                guard !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rawMessages.append(NormalizedMessage(
                    itemKey: key,
                    kind: .agent(role: message.role),
                    text: scrubbed,
                    sideChatRole: message.role,
                    sideChatText: scrubbed,
                    turnIndex: currentTurnIndex,
                    precedingAgentTextForShortReply: nil,
                    sourceMessageIndex: nil
                ))
                lastAgentOrReportText = scrubbed

            case "tool-summary":
                result.excludedToolCallCount += 1

            default:
                result.excludedOtherCount += 1
            }
        }

        applyCollapsedMessages(
            rawMessages,
            unfinishedTurnIndex: nil,
            into: &result
        )
        return result
    }

    private static func appendClassifiedUserInput(
        rawText: String,
        origin: TranscriptRequestOrigin?,
        attachmentNames: [String],
        itemKey: String,
        turnIndex: Int,
        into result: inout NormalizedConversation,
        rawMessages: inout [NormalizedMessage],
        lastAgentOrReportText: inout String?
    ) {
        if origin == .provider || CodexAsyncQuestionReply.isSkip(rawText) {
            result.excludedOtherCount += 1
            return
        }
        if let attached = YardletContextEnvelope.parse(rawText) {
            guard !attached.message.isEmpty || !attachmentNames.isEmpty else {
                result.excludedOtherCount += 1
                return
            }
            appendClassifiedUserInput(rawText: attached.message, origin: origin, attachmentNames: attachmentNames,
                                      itemKey: itemKey, turnIndex: turnIndex, into: &result, rawMessages: &rawMessages,
                                      lastAgentOrReportText: &lastAgentOrReportText)
            return
        }

        if let taskMessage = TaskMessage.parse(rawText) {
            let cleanName = taskMessage.senderName
                .map { CredentialText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let cleanSenderID = CredentialText.scrub(taskMessage.senderID)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let scrubbedBody = CredentialText.scrub(taskMessage.body)
            let combinedBody = combineText(scrubbedBody, attachmentNames: attachmentNames)
            let scrubbedRaw = combineText(CredentialText.scrub(rawText), attachmentNames: attachmentNames)

            let primaryKind: NormalizedMessage.Kind
            if taskMessage.relation == .external
                || taskMessage.senderID.hasPrefix(ExternalAgentToolCatalog.sessionPrefix) {
                primaryKind = .externalAgent(senderName: cleanName)
            } else {
                switch taskMessage.relation {
                case .parent:
                    primaryKind = .delegatedParent(senderID: cleanSenderID, senderName: cleanName)
                case .task:
                    primaryKind = .taskReport(senderName: cleanName)
                case .itself:
                    primaryKind = .scheduledTask(name: cleanName)
                case .external:
                    primaryKind = .externalAgent(senderName: cleanName)
                }
            }

            var primaryMessageIndex: Int? = nil
            if !combinedBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                primaryMessageIndex = rawMessages.count
                rawMessages.append(NormalizedMessage(
                    itemKey: itemKey,
                    kind: primaryKind,
                    text: combinedBody,
                    sideChatRole: "user",
                    sideChatText: scrubbedRaw,
                    turnIndex: turnIndex,
                    precedingAgentTextForShortReply: nil,
                    sourceMessageIndex: nil
                ))
                if case .delegatedParent = primaryKind {
                } else {
                    lastAgentOrReportText = combinedBody
                }
            }

            for (quoteIndex, quote) in taskMessage.quotes.enumerated() {
                let scrubbedQuote = CredentialText.scrub(quote.text)
                guard !scrubbedQuote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rawMessages.append(NormalizedMessage(
                    itemKey: "\(itemKey)#quote-\(quoteIndex + 1)",
                    kind: .quotedPerson(senderName: cleanName, isAnswer: quote.isAnswer),
                    text: scrubbedQuote,
                    sideChatRole: "user",
                    sideChatText: scrubbedQuote,
                    turnIndex: turnIndex,
                    precedingAgentTextForShortReply: nil,
                    sourceMessageIndex: primaryMessageIndex
                ))
            }
            return
        }

        if let notification = ClaudeTaskNotification.parse(rawText) {
            let scrubbedSummary = CredentialText.scrub(notification.summary)
            let combined = combineText(scrubbedSummary, attachmentNames: attachmentNames)
            guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let scrubbedStatus = notification.status
                .map { CredentialText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }
            rawMessages.append(NormalizedMessage(
                itemKey: itemKey,
                kind: .taskNotification(status: scrubbedStatus),
                text: combined,
                sideChatRole: "user",
                sideChatText: combineText(CredentialText.scrub(rawText), attachmentNames: attachmentNames),
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = combined
            return
        }

        if origin == .scheduled {
            let schedule = ClaudeScheduledPrompt.reading(rawText)
            let name: String? = switch schedule.kind {
            case .checkIn: nil
            case let .task(taskName):
                CredentialText.scrub(taskName).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let scrubbed = CredentialText.scrub(schedule.instructions)
            let combined = combineText(scrubbed, attachmentNames: attachmentNames)
            guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            rawMessages.append(NormalizedMessage(
                itemKey: itemKey,
                kind: .scheduledTask(name: name?.isEmpty == false ? name : nil),
                text: combined,
                sideChatRole: "user",
                sideChatText: combineText(CredentialText.scrub(rawText), attachmentNames: attachmentNames),
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = combined
            return
        }

        if let heartbeat = ConversationScheduledTaskMessage.parse(rawText) {
            let scrubbed = CredentialText.scrub(heartbeat.instructions)
            let combined = combineText(scrubbed, attachmentNames: attachmentNames)
            guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let name = heartbeat.automationID
                .map { CredentialText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }
            rawMessages.append(NormalizedMessage(
                itemKey: itemKey,
                kind: .scheduledTask(name: name),
                text: combined,
                sideChatRole: "user",
                sideChatText: combineText(CredentialText.scrub(rawText), attachmentNames: attachmentNames),
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = combined
            return
        }

        let claudeScheduled = ClaudeScheduledPrompt.reading(rawText)
        if case let .task(taskName) = claudeScheduled.kind {
            let scrubbed = CredentialText.scrub(claudeScheduled.instructions)
            let combined = combineText(scrubbed, attachmentNames: attachmentNames)
            guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let cleanName = CredentialText.scrub(taskName).trimmingCharacters(in: .whitespacesAndNewlines)
            rawMessages.append(NormalizedMessage(
                itemKey: itemKey,
                kind: .scheduledTask(name: cleanName.isEmpty ? nil : cleanName),
                text: combined,
                sideChatRole: "user",
                sideChatText: combineText(CredentialText.scrub(rawText), attachmentNames: attachmentNames),
                turnIndex: turnIndex,
                precedingAgentTextForShortReply: nil,
                sourceMessageIndex: nil
            ))
            lastAgentOrReportText = combined
            return
        }

        if YardletSystemNotice.parse(rawText) != nil {
            result.excludedOtherCount += 1
            return
        }

        let readable = ClaudeBashMessage.readableText(of: rawText) ?? rawText
        let scrubbed = CredentialText.scrub(readable)
        let combined = combineText(scrubbed, attachmentNames: attachmentNames)
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        rawMessages.append(NormalizedMessage(
            itemKey: itemKey,
            kind: .person,
            text: combined,
            sideChatRole: "user",
            sideChatText: combined,
            turnIndex: turnIndex,
            precedingAgentTextForShortReply: lastAgentOrReportText,
            sourceMessageIndex: nil
        ))
    }

    private static func combineText(_ text: String, attachmentNames: [String]) -> String {
        guard !attachmentNames.isEmpty else { return text }
        return ([text].filter { !$0.isEmpty } + attachmentNames).joined(separator: "\n")
    }

    private static func applyCollapsedMessages(
        _ rawMessages: [NormalizedMessage],
        unfinishedTurnIndex: Int?,
        into result: inout NormalizedConversation
    ) {
        var lastAssistantIndexByTurn: [Int: Int] = [:]
        var lastPlanIndexByTurn: [Int: Int] = [:]
        for (index, message) in rawMessages.enumerated() {
            switch message.kind {
            case .agent(role: "assistant"):
                lastAssistantIndexByTurn[message.turnIndex] = index
            case .agent(role: "assistant-plan"):
                lastPlanIndexByTurn[message.turnIndex] = index
            default:
                break
            }
        }

        var remappedIndices: [Int: Int] = [:]
        var kept: [NormalizedMessage] = []
        kept.reserveCapacity(rawMessages.count)
        var droppedCount = 0
        var firstDroppedKey: String? = nil
        var lastDroppedKey: String? = nil

        for (index, message) in rawMessages.enumerated() {
            let isUnfinishedTurn = unfinishedTurnIndex == message.turnIndex
            if !isUnfinishedTurn {
                switch message.kind {
                case .agent(role: "assistant"):
                    if lastAssistantIndexByTurn[message.turnIndex] != index {
                        droppedCount += 1
                        if firstDroppedKey == nil { firstDroppedKey = message.itemKey }
                        lastDroppedKey = message.itemKey
                        continue
                    }
                case .agent(role: "assistant-plan"):
                    if lastPlanIndexByTurn[message.turnIndex] != index {
                        droppedCount += 1
                        if firstDroppedKey == nil { firstDroppedKey = message.itemKey }
                        lastDroppedKey = message.itemKey
                        continue
                    }
                default:
                    break
                }
            }
            let newIndex = kept.count
            remappedIndices[index] = newIndex
            let remappedSource = message.sourceMessageIndex.flatMap { remappedIndices[$0] }
            kept.append(NormalizedMessage(
                itemKey: message.itemKey,
                kind: message.kind,
                text: message.text,
                sideChatRole: message.sideChatRole,
                sideChatText: message.sideChatText,
                turnIndex: message.turnIndex,
                precedingAgentTextForShortReply: message.precedingAgentTextForShortReply,
                sourceMessageIndex: remappedSource
            ))
        }

        result.messages = kept
        result.excludedIntermediateAgentReplyCount = droppedCount
        result.firstExcludedIntermediateKey = firstDroppedKey
        result.lastExcludedIntermediateKey = lastDroppedKey
    }

    static func changedFilePaths(fromToolInput input: String?, toolName: String, activityKind: String) -> [String] {
        guard let input, isFileModifyingTool(toolName) || isFileModifyingTool(activityKind) else { return [] }
        return extractFilePaths(fromArguments: input, toolName: toolName, activityKind: activityKind)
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
        let recorded = ConversationArchiveProjection.diffPaths(from: metadata)
        guard recorded.isEmpty else { return recorded }
        var paths: [String] = []
        let activityKind = metadata?["activityKind"] ?? ""
        let modifying = isFileModifyingTool(toolCall.toolName) || isFileModifyingTool(activityKind)
        guard modifying else { return paths }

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

        if trimmed.hasPrefix("{"), let object = decodeJSONObject(trimmed) {
            return filePaths(inJSONObject: object)
        }
        let blocks = trimmed.components(separatedBy: "\n\n")
        if blocks.count > 1, let object = blocks.lazy.compactMap({ block -> [String: JSONValue]? in
            let candidate = block.trimmingCharacters(in: .whitespacesAndNewlines)
            return candidate.hasPrefix("{") ? decodeJSONObject(candidate) : nil
        }).first {
            let found = filePaths(inJSONObject: object)
            if !found.isEmpty { return found }
        }
        let keyed = filePathsFromKeyValueLines(trimmed)
        if !keyed.isEmpty { return keyed }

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

    private static func decodeJSONObject(_ text: String) -> [String: JSONValue]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    private static func filePaths(inJSONObject object: [String: JSONValue]) -> [String] {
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

    private static let filePathLineKeys: Set<String> = Set(filePathJSONKeys.map { $0.lowercased() })

    private static func filePathsFromKeyValueLines(_ text: String) -> [String] {
        var found: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = rawLine.first, !first.isWhitespace,
                  let separator = rawLine.range(of: ": ") else { continue }
            let key = rawLine[..<separator.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
            guard filePathLineKeys.contains(key) else { continue }
            let value = rawLine[separator.upperBound...].trimmingCharacters(in: .whitespaces)
            if looksLikeFilePath(value) {
                found.append(value)
            }
        }
        return found.count == 1 ? found : []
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
        additionalSections: [ContextBundleAdditionalSection],
        mode: AssemblyMode = .full
    ) -> BuildOutput {
        let isDelta = mode == .delta
        let allNormalizedMessages: [SideChatContext.Message] = normalized.messages.compactMap { message in
            if case .quotedPerson = message.kind, message.sourceMessageIndex != nil {
                return nil
            }
            return SideChatContext.Message(role: message.sideChatRole, text: message.sideChatText)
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
                excludedIntermediateAgentReplyCount: normalized.excludedIntermediateAgentReplyCount,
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

        var initialRequest: PreparedInitialRequest? = nil
        var followUpUsers: [PreparedUserInstruction] = []
        var recentTimeline: [RecentTimelineEntry] = []
        var agentPositionsInTimeline: [Int] = []
        var userCounter = 0

        for (index, message) in normalized.messages.enumerated() {
            switch message.kind {
            case .person:
                userCounter += 1
                if initialRequest == nil, !isDelta {
                    initialRequest = PreparedInitialRequest(
                        messageIndex: index,
                        itemKey: message.itemKey,
                        isDirectPerson: true,
                        renderedBlock: ContextBundleStructure.escaped(message.text),
                        tokenCost: ContextBundleTokenEstimator.estimate(ContextBundleStructure.escaped(message.text)) + 1
                    )
                    let formatted = formatRecentMessage(message)
                    recentTimeline.append(RecentTimelineEntry(
                        normalizedIndex: index,
                        isDirectPerson: true,
                        isInitialDirectPerson: true,
                        formatted: formatted,
                        tokenCost: ContextBundleTokenEstimator.estimate(formatted) + 1
                    ))
                } else {
                    let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isShort = !trimmed.isEmpty && trimmed.count <= configuration.shortUserMessageCharacterLimit
                    let attached: String? = isShort
                        ? message.precedingAgentTextForShortReply.flatMap {
                            lastParagraph(of: $0, maxCharacters: configuration.maxAttachedAgentExcerptCharacters)
                        }
                        : nil
                    let renderedBlock = formatUserInstruction(
                        userNumber: userCounter,
                        text: message.text,
                        attachedPrecedingParagraph: attached
                    )
                    followUpUsers.append(PreparedUserInstruction(
                        messageIndex: index,
                        userNumber: userCounter,
                        itemKey: message.itemKey,
                        text: message.text,
                        attachedPrecedingParagraph: attached,
                        renderedBlock: renderedBlock,
                        tokenCost: ContextBundleTokenEstimator.estimate(renderedBlock) + 1
                    ))
                    let formatted = formatRecentMessage(message)
                    recentTimeline.append(RecentTimelineEntry(
                        normalizedIndex: index,
                        isDirectPerson: true,
                        isInitialDirectPerson: false,
                        formatted: formatted,
                        tokenCost: ContextBundleTokenEstimator.estimate(formatted) + 1
                    ))
                }

            case let .quotedPerson(senderName, isAnswer):
                userCounter += 1
                let renderedBlock = formatQuotedPersonInstruction(
                    userNumber: userCounter,
                    senderName: senderName,
                    isAnswer: isAnswer,
                    text: message.text
                )
                followUpUsers.append(PreparedUserInstruction(
                    messageIndex: index,
                    userNumber: userCounter,
                    itemKey: message.itemKey,
                    text: message.text,
                    attachedPrecedingParagraph: nil,
                    renderedBlock: renderedBlock,
                    tokenCost: ContextBundleTokenEstimator.estimate(renderedBlock) + 1
                ))

            case let .delegatedParent(senderID, senderName):
                if initialRequest == nil, !isDelta {
                    let renderedBlock = formatDelegatedInitialRequest(
                        senderID: senderID,
                        senderName: senderName,
                        text: message.text
                    )
                    initialRequest = PreparedInitialRequest(
                        messageIndex: index,
                        itemKey: message.itemKey,
                        isDirectPerson: false,
                        renderedBlock: renderedBlock,
                        tokenCost: ContextBundleTokenEstimator.estimate(renderedBlock) + 1
                    )
                } else {
                    let formatted = formatRecentMessage(message)
                    agentPositionsInTimeline.append(recentTimeline.count)
                    recentTimeline.append(RecentTimelineEntry(
                        normalizedIndex: index,
                        isDirectPerson: false,
                        isInitialDirectPerson: false,
                        formatted: formatted,
                        tokenCost: ContextBundleTokenEstimator.estimate(formatted) + 1
                    ))
                }

            case .taskReport, .externalAgent, .scheduledTask, .taskNotification, .agent:
                let formatted = formatRecentMessage(message)
                agentPositionsInTimeline.append(recentTimeline.count)
                recentTimeline.append(RecentTimelineEntry(
                    normalizedIndex: index,
                    isDirectPerson: false,
                    isInitialDirectPerson: false,
                    formatted: formatted,
                    tokenCost: ContextBundleTokenEstimator.estimate(formatted) + 1
                ))
            }
        }

        var recentPrefixTokens = Array(repeating: 0, count: recentTimeline.count + 1)
        for i in 0..<recentTimeline.count {
            recentPrefixTokens[i + 1] = recentPrefixTokens[i] + recentTimeline[i].tokenCost
        }

        let recentStartIndexForKeptAgents: (Int, Bool) -> Int = { keptAgents, includeInitialUser in
            guard keptAgents > 0, !agentPositionsInTimeline.isEmpty else { return recentTimeline.count }
            let clamped = min(keptAgents, agentPositionsInTimeline.count)
            let firstAgentPos = agentPositionsInTimeline[agentPositionsInTimeline.count - clamped]
            let prevAgentPos = (agentPositionsInTimeline.count - clamped > 0)
                ? agentPositionsInTimeline[agentPositionsInTimeline.count - clamped - 1]
                : -1
            var start = firstAgentPos
            while start - 1 > prevAgentPos && recentTimeline[start - 1].isDirectPerson {
                if !includeInitialUser && recentTimeline[start - 1].isInitialDirectPerson {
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
        let maxBudget = configuration.maxTokenBudget
        let allAdditionalSet = Set(preparedAdditional.indices)
        let noteText = configuration.historyNote

        let lastAgentOrdinal = agentPositionsInTimeline.lastIndex { position in
            if case .agent = normalized.messages[recentTimeline[position].normalizedIndex].kind { return true }
            return false
        }
        let forcedAgentCount = lastAgentOrdinal == nil ? 0 : 1
        let lastAgentPosition = lastAgentOrdinal.map { agentPositionsInTimeline[$0] }
        let otherAgentPositions = agentPositionsInTimeline.filter { $0 != lastAgentPosition }
        var otherAgentPrefixTokens = Array(repeating: 0, count: otherAgentPositions.count + 1)
        for i in 0..<otherAgentPositions.count {
            otherAgentPrefixTokens[i + 1] = otherAgentPrefixTokens[i] + recentTimeline[otherAgentPositions[i]].tokenCost
        }
        let truncatedLastAgent: (formatted: String, tokenCost: Int)? = lastAgentPosition.flatMap { position in
            let message = normalized.messages[recentTimeline[position].normalizedIndex]
            let limit = configuration.lastAgentReplyTokenLimit
            guard ContextBundleTokenEstimator.estimate(message.text) > limit else { return nil }
            let formatted = formatTruncatedAgentReply(message, tail: tail(of: message.text, maxTokens: limit))
            return (formatted, ContextBundleTokenEstimator.estimate(formatted) + 1)
        }

        let fileReserveTokens = max(1, budget / 8)
        let reservedFileCount: Int = {
            var count = 0
            while count < fileLines.count,
                  filePrefixTokens[fileLines.count] - filePrefixTokens[fileLines.count - count - 1] <= fileReserveTokens {
                count += 1
            }
            return count
        }()
        let essentialAdditional = Set(preparedAdditional.indices.filter {
            preparedAdditional[$0].section.priority >= ContextBundleAdditionalSection.essentialPriority
        })
        let additionalEvictionOrder = preparedAdditional.indices.sorted { lhs, rhs in
            let a = preparedAdditional[lhs]
            let b = preparedAdditional[rhs]
            if a.section.priority != b.section.priority {
                return a.section.priority < b.section.priority
            }
            return a.insertionIndex > b.insertionIndex
        }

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

        func compactAgentPositions(_ plan: LayoutPlan) -> (kept: [Int], omitted: ArraySlice<Int>) {
            let extra = min(otherAgentPositions.count, max(0, plan.keptAgentReplyCount - forcedAgentCount))
            let omitted = otherAgentPositions.prefix(otherAgentPositions.count - extra)
            var kept = Array(otherAgentPositions.suffix(extra))
            if let lastAgentPosition, plan.keptAgentReplyCount > 0 {
                kept.append(lastAgentPosition)
                kept.sort()
            }
            return (kept, omitted)
        }

        func estimatePlanTokens(_ plan: LayoutPlan) -> Int {
            var total = baseFramingOverhead

            if let initial = initialRequest {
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

            let omittedAgents = agentPositionsInTimeline.count - plan.keptAgentReplyCount
            if omittedAgents > 0 {
                total += 22
            }
            if agentPositionsInTimeline.isEmpty {
                total += 8
            } else if plan.compactRecent {
                let extra = min(otherAgentPositions.count, max(0, plan.keptAgentReplyCount - forcedAgentCount))
                total += otherAgentPrefixTokens[otherAgentPositions.count]
                    - otherAgentPrefixTokens[otherAgentPositions.count - extra]
                if let lastAgentPosition, plan.keptAgentReplyCount > 0 {
                    if plan.truncateLastAgentReply, let truncatedLastAgent {
                        total += truncatedLastAgent.tokenCost
                    } else {
                        total += recentTimeline[lastAgentPosition].tokenCost
                    }
                }
            } else if plan.keptAgentReplyCount > 0 {
                let startIdx = recentStartIndexForKeptAgents(plan.keptAgentReplyCount, plan.keepInitialRequest)
                total += recentPrefixTokens[recentTimeline.count] - recentPrefixTokens[startIdx]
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

        func largestCount(in range: ClosedRange<Int>, fitting limit: Int, probe: (Int) -> LayoutPlan) -> Int {
            var low = range.lowerBound
            var high = range.upperBound
            while low < high {
                let mid = (low + high + 1) / 2
                if estimatePlanTokens(probe(mid)) <= limit {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            return low
        }

        func fitPlan(keepInitialRequest: Bool, forceCompact: Bool = false) -> LayoutPlan {
            var plan = LayoutPlan(
                keepInitialRequest: keepInitialRequest && initialRequest != nil,
                keptFollowUpUserCount: followUpUsers.count,
                keptAgentReplyCount: agentPositionsInTimeline.count,
                keptChangedFileCount: fileLines.count,
                keptAdditionalIndices: allAdditionalSet,
                ceiling: budget
            )

            if !forceCompact, estimatePlanTokens(plan) <= budget {
                return plan
            }

            plan.compactRecent = true
            plan.keptAgentReplyCount = forcedAgentCount
            if estimatePlanTokens(plan) > budget, truncatedLastAgent != nil {
                plan.truncateLastAgentReply = true
            }

            var core = plan
            core.keptChangedFileCount = 0
            core.keptAdditionalIndices = essentialAdditional
            let coreTokens = estimatePlanTokens(core)
            plan.ceiling = coreTokens > budget ? maxBudget : budget
            plan.keepsFileReserve = coreTokens > maxBudget
            let ceiling = plan.ceiling

            for idx in additionalEvictionOrder where !essentialAdditional.contains(idx) {
                guard estimatePlanTokens(plan) > budget else { break }
                plan.keptAdditionalIndices.remove(idx)
            }
            if estimatePlanTokens(plan) > budget {
                plan.keptChangedFileCount = min(plan.keptChangedFileCount, reservedFileCount)
            }
            if !plan.keepsFileReserve, estimatePlanTokens(plan) > ceiling, plan.keptChangedFileCount > 0 {
                let base = plan
                plan.keptChangedFileCount = largestCount(in: 0...plan.keptChangedFileCount, fitting: ceiling) {
                    var probe = base
                    probe.keptChangedFileCount = $0
                    return probe
                }
            }
            if estimatePlanTokens(plan) > ceiling,
               plan.keepInitialRequest,
               initialRequest?.isDirectPerson == false,
               !followUpUsers.isEmpty {
                plan.keepInitialRequest = false
            }
            if estimatePlanTokens(plan) > ceiling, !followUpUsers.isEmpty {
                let base = plan
                plan.keptFollowUpUserCount = largestCount(in: 0...followUpUsers.count, fitting: ceiling) {
                    var probe = base
                    probe.keptFollowUpUserCount = $0
                    return probe
                }
            }
            for idx in additionalEvictionOrder where essentialAdditional.contains(idx) {
                guard estimatePlanTokens(plan) > ceiling else { break }
                plan.keptAdditionalIndices.remove(idx)
            }
            if estimatePlanTokens(plan) > ceiling, plan.keptChangedFileCount > 0 {
                let base = plan
                plan.keptChangedFileCount = largestCount(in: 0...plan.keptChangedFileCount, fitting: ceiling) {
                    var probe = base
                    probe.keptChangedFileCount = $0
                    return probe
                }
            }

            for idx in additionalEvictionOrder.reversed() where !plan.keptAdditionalIndices.contains(idx) {
                var probe = plan
                probe.keptAdditionalIndices.insert(idx)
                if estimatePlanTokens(probe) <= budget {
                    plan = probe
                }
            }
            if plan.keptChangedFileCount < fileLines.count, estimatePlanTokens(plan) < budget {
                let base = plan
                plan.keptChangedFileCount = largestCount(in: plan.keptChangedFileCount...fileLines.count, fitting: budget) {
                    var probe = base
                    probe.keptChangedFileCount = $0
                    return probe
                }
            }
            if plan.keptAgentReplyCount < agentPositionsInTimeline.count, estimatePlanTokens(plan) < budget {
                let base = plan
                plan.keptAgentReplyCount = largestCount(
                    in: plan.keptAgentReplyCount...agentPositionsInTimeline.count,
                    fitting: budget
                ) {
                    var probe = base
                    probe.keptAgentReplyCount = $0
                    return probe
                }
            }
            return plan
        }

        let minimalWithInitial = LayoutPlan(
            keepInitialRequest: initialRequest != nil,
            keptFollowUpUserCount: 0,
            keptAgentReplyCount: 0,
            keptChangedFileCount: 0,
            keptAdditionalIndices: [],
            compactRecent: true,
            ceiling: maxBudget
        )
        let initialFitsBudget = initialRequest != nil && estimatePlanTokens(minimalWithInitial) <= maxBudget
        var plan = fitPlan(keepInitialRequest: initialFitsBudget)

        func renderForPlan(_ currentPlan: LayoutPlan) -> (bundle: ContextBundle, includedMessages: [SideChatContext.Message]) {
            let keptFollowUps = currentPlan.keptFollowUpUserCount > 0
                ? Array(followUpUsers[(followUpUsers.count - currentPlan.keptFollowUpUserCount)...])
                : []
            let omittedFollowUpsCount = followUpUsers.count - keptFollowUps.count
            let omittedFollowUpSlice = followUpUsers.prefix(omittedFollowUpsCount)

            let omittedAgentsCount = agentPositionsInTimeline.count - currentPlan.keptAgentReplyCount
            let recentPositions: [Int]
            let omittedAgentTimelinePositions: ArraySlice<Int>
            if currentPlan.compactRecent {
                let compact = compactAgentPositions(currentPlan)
                recentPositions = compact.kept
                omittedAgentTimelinePositions = compact.omitted
            } else {
                let recentStart = currentPlan.keptAgentReplyCount > 0
                    ? recentStartIndexForKeptAgents(currentPlan.keptAgentReplyCount, currentPlan.keepInitialRequest)
                    : recentTimeline.count
                recentPositions = Array(recentStart..<recentTimeline.count)
                omittedAgentTimelinePositions = agentPositionsInTimeline.prefix(omittedAgentsCount)
            }

            let keptFiles = currentPlan.keptChangedFileCount > 0
                ? Array(normalized.changedFiles[(normalized.changedFiles.count - currentPlan.keptChangedFileCount)...])
                : []
            let omittedFilesCount = normalized.changedFiles.count - keptFiles.count

            let initialBody: String
            let initialIncludedCount: Int
            let initialOmittedCount: Int
            if let initial = initialRequest {
                if currentPlan.keepInitialRequest {
                    initialBody = initial.renderedBlock
                    initialIncludedCount = 1
                    initialOmittedCount = 0
                } else {
                    initialBody = "[Initial request omitted to stay within the \(currentPlan.ceiling)-token budget.]"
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
                if isDelta {
                    instructionsBody = "(No new instructions from the person.)"
                } else if initialRequest?.isDirectPerson == true {
                    instructionsBody = "(No additional instructions beyond the initial request.)"
                } else {
                    instructionsBody = "(No direct person instructions recorded.)"
                }
            } else {
                var parts: [String] = []
                if omittedFollowUpsCount > 0 {
                    let noun = omittedFollowUpsCount == 1 ? "message" : "messages"
                    parts.append("[Earlier person messages omitted: \(omittedFollowUpsCount) earlier person \(noun) omitted to stay within the \(currentPlan.ceiling)-token budget.]")
                }
                parts.append(contentsOf: keptFollowUps.map(\.renderedBlock))
                instructionsBody = parts.joined(separator: "\n\n")
            }

            let recentBody: String
            if agentPositionsInTimeline.isEmpty {
                recentBody = "(No agent replies yet.)"
            } else {
                var parts: [String] = []
                if omittedAgentsCount > 0 {
                    let noun = omittedAgentsCount == 1 ? "reply" : "replies"
                    parts.append("[Earlier agent replies omitted: \(omittedAgentsCount) earlier agent \(noun) omitted to stay within the \(budget)-token budget.]")
                }
                if currentPlan.keptAgentReplyCount > 0 {
                    parts.append(contentsOf: recentPositions.map { position in
                        if currentPlan.truncateLastAgentReply, position == lastAgentPosition, let truncatedLastAgent {
                            return truncatedLastAgent.formatted
                        }
                        return recentTimeline[position].formatted
                    })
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
                    parts.append("[Earlier changed files omitted: \(omittedFilesCount) earlier file \(noun) omitted to stay within the \(currentPlan.ceiling)-token budget.]")
                }
                parts.append(contentsOf: keptFiles.map { "- \($0)" })
                filesBody = parts.joined(separator: "\n")
            }

            let deltaHasOmissions = omittedFollowUpsCount > 0 || omittedAgentsCount > 0 || omittedFilesCount > 0
            let localNoteBody: String? = isDelta
                ? (configuration.hasYardletTools && deltaHasOmissions ? ContextBundleConfiguration.yardletToolsSearchNote : nil)
                : noteText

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

            var drafts: [OrderedSectionDraft] = []
            if !isDelta {
                drafts.append(OrderedSectionDraft(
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
                ))
            }
            drafts.append(OrderedSectionDraft(
                section: makeSection(
                    id: ContextBundleSectionKind.userInstructionsAndDecisions.defaultID,
                    kind: .userInstructionsAndDecisions,
                    title: isDelta
                        ? Self.interveningInstructionsTitle
                        : ContextBundleSectionKind.userInstructionsAndDecisions.defaultTitle,
                    order: ContextBundleSectionKind.userInstructionsAndDecisions.defaultOrder,
                    body: instructionsBody,
                    includedItemCount: keptFollowUps.count,
                    omittedItemCount: omittedFollowUpsCount
                ),
                insertionIndex: -4
            ))
            drafts.append(OrderedSectionDraft(
                section: makeSection(
                    id: ContextBundleSectionKind.recentConversation.defaultID,
                    kind: .recentConversation,
                    title: isDelta
                        ? Self.interveningConversationTitle
                        : ContextBundleSectionKind.recentConversation.defaultTitle,
                    order: ContextBundleSectionKind.recentConversation.defaultOrder,
                    body: recentBody,
                    includedItemCount: currentPlan.keptAgentReplyCount > 0 ? recentPositions.count : 0,
                    omittedItemCount: omittedAgentsCount
                ),
                insertionIndex: -3
            ))
            drafts.append(OrderedSectionDraft(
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
            ))
            if let localNoteBody, !localNoteBody.isEmpty {
                drafts.append(OrderedSectionDraft(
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
                ))
            }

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
                    firstOmittedItemKey: omittedAgentTimelinePositions.first.map {
                        normalized.messages[recentTimeline[$0].normalizedIndex].itemKey
                    },
                    lastOmittedItemKey: omittedAgentTimelinePositions.last.map {
                        normalized.messages[recentTimeline[$0].normalizedIndex].itemKey
                    }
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
            if initialOmittedCount > 0, let initial = initialRequest {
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

            let initialCountsAsPerson = initialRequest?.isDirectPerson == true
            let totalUsers = (initialCountsAsPerson ? 1 : 0) + followUpUsers.count
            let includedUsers = (initialCountsAsPerson && currentPlan.keepInitialRequest ? 1 : 0) + keptFollowUps.count
            let omittedUsers = totalUsers - includedUsers
            let shortWithContext = keptFollowUps.count { $0.attachedPrecedingParagraph != nil }

            let manifest = ContextBundleManifest(
                tokenBudget: budget,
                estimatedTokens: totalEstimatedTokens,
                sourceItemCount: normalized.sourceItemCount,
                totalUserMessages: totalUsers,
                includedUserMessages: includedUsers,
                omittedUserMessages: omittedUsers,
                totalAgentReplies: agentPositionsInTimeline.count,
                includedAgentReplies: currentPlan.keptAgentReplyCount,
                omittedAgentReplies: omittedAgentsCount,
                shortUserMessagesWithAttachedContext: shortWithContext,
                totalChangedFiles: normalized.changedFiles.count,
                includedChangedFiles: keptFiles.count,
                omittedChangedFiles: omittedFilesCount,
                excludedIntermediateAgentReplyCount: normalized.excludedIntermediateAgentReplyCount,
                excludedReasoningCount: normalized.excludedReasoningCount,
                excludedToolCallCount: normalized.excludedToolCallCount,
                excludedPermissionCount: normalized.excludedPermissionCount,
                excludedOtherCount: normalized.excludedOtherCount,
                omittedAdditionalSectionIDs: omittedAdditionalIDs,
                omissions: omissions,
                sections: sectionManifests
            )

            var includedMessageIndices = Set<Int>()
            if currentPlan.keepInitialRequest, let initial = initialRequest {
                includedMessageIndices.insert(initial.messageIndex)
            }
            for item in keptFollowUps {
                includedMessageIndices.insert(item.messageIndex)
            }
            if currentPlan.keptAgentReplyCount > 0 {
                for position in recentPositions {
                    includedMessageIndices.insert(recentTimeline[position].normalizedIndex)
                }
            }
            let includedMessages: [SideChatContext.Message] = includedMessageIndices.sorted().compactMap { idx in
                let message = normalized.messages[idx]
                if case .quotedPerson = message.kind,
                   let sourceIdx = message.sourceMessageIndex,
                   includedMessageIndices.contains(sourceIdx) {
                    return nil
                }
                return SideChatContext.Message(role: message.sideChatRole, text: message.sideChatText)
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
        while true {
            let actual = result.bundle.manifest.estimatedTokens
            let keptNonEssential = additionalEvictionOrder.first {
                plan.keptAdditionalIndices.contains($0) && !essentialAdditional.contains($0)
            }
            let keptEssential = additionalEvictionOrder.first {
                plan.keptAdditionalIndices.contains($0) && essentialAdditional.contains($0)
            }
            if !plan.compactRecent {
                guard actual > budget else { break }
                plan = fitPlan(keepInitialRequest: plan.keepInitialRequest, forceCompact: true)
            } else if actual > budget, plan.keptAgentReplyCount > forcedAgentCount {
                plan.keptAgentReplyCount -= 1
            } else if actual > budget, !plan.truncateLastAgentReply, truncatedLastAgent != nil {
                plan.truncateLastAgentReply = true
            } else if actual > budget, let keptNonEssential {
                plan.keptAdditionalIndices.remove(keptNonEssential)
            } else if actual > budget, plan.keptChangedFileCount > reservedFileCount {
                plan.keptChangedFileCount = reservedFileCount
            } else if actual <= plan.ceiling {
                break
            } else if !plan.keepsFileReserve, plan.keptChangedFileCount > 0 {
                plan.keptChangedFileCount -= 1
            } else if plan.keepInitialRequest, initialRequest?.isDirectPerson == false, !followUpUsers.isEmpty {
                plan.keepInitialRequest = false
            } else if plan.keptFollowUpUserCount > 0 {
                plan.keptFollowUpUserCount -= 1
            } else if let keptEssential {
                plan.keptAdditionalIndices.remove(keptEssential)
            } else if plan.keptChangedFileCount > 0 {
                plan.keptChangedFileCount -= 1
            } else if plan.keepInitialRequest {
                plan = fitPlan(keepInitialRequest: false, forceCompact: true)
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
        if normalized.excludedIntermediateAgentReplyCount > 0 {
            records.append(ContextBundleOmissionRecord(
                category: .intermediateAgentReplies,
                count: normalized.excludedIntermediateAgentReplyCount,
                reason: "excluded_by_policy",
                firstOmittedItemKey: normalized.firstExcludedIntermediateKey,
                lastOmittedItemKey: normalized.lastExcludedIntermediateKey
            ))
        }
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

    private static let interveningInstructionsTitle = "Intervening Instructions and Decisions"
    private static let interveningConversationTitle = "Intervening Conversation"

    static let emptyBodies: Set<String> = [
        "(No initial user request recorded.)",
        "(No new instructions from the person.)",
        "(No additional instructions beyond the initial request.)",
        "(No direct person instructions recorded.)",
        "(No agent replies yet.)",
        "(None)",
    ]

    static func titles(of kind: ContextBundleSectionKind) -> [String] {
        switch kind {
        case .userInstructionsAndDecisions: [kind.defaultTitle, interveningInstructionsTitle]
        case .recentConversation: [kind.defaultTitle, interveningConversationTitle]
        case .initialRequest, .changedFiles, .localArchiveSearchNote, .custom: [kind.defaultTitle]
        }
    }

    private static func tail(of text: String, maxTokens: Int) -> String {
        guard ContextBundleTokenEstimator.estimate(text) > maxTokens else { return text }
        var low = 0
        var high = min(text.count, max(1, maxTokens * 4))
        while low < high {
            let mid = (low + high + 1) / 2
            if ContextBundleTokenEstimator.estimate(String(text.suffix(mid))) <= maxTokens {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(text.suffix(low))
    }

    private static func formatTruncatedAgentReply(_ message: NormalizedMessage, tail: String) -> String {
        let label: String
        if case let .agent(role) = message.kind, role == "assistant-plan" {
            label = "**Assistant (Plan):**"
        } else {
            label = "**Assistant:**"
        }
        return "\(label)\n[Beginning of this reply omitted to stay within the token budget; its end follows.]\n…\(ContextBundleStructure.escaped("…" + tail).dropFirst())"
    }

    private static func formatDelegatedInitialRequest(
        senderID: String,
        senderName: String?,
        text: String
    ) -> String {
        let header: String
        if let senderName, !senderName.isEmpty {
            header = "[Delegated from task \"\(senderName)\"]"
        } else if !senderID.isEmpty {
            header = "[Delegated from parent task (\(senderID))]"
        } else {
            header = "[Delegated from parent task]"
        }
        return "\(header)\n\(ContextBundleStructure.escaped(text))"
    }

    private static func formatUserInstruction(
        userNumber: Int,
        text: String,
        attachedPrecedingParagraph: String?
    ) -> String {
        var lines: [String] = ["[User #\(userNumber)]"]
        if let paragraph = attachedPrecedingParagraph {
            lines.append("> Preceding agent reply:")
            for line in paragraph.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append(line.isEmpty ? ">" : "> \(line)")
            }
        }
        lines.append(ContextBundleStructure.escaped(text))
        return lines.joined(separator: "\n")
    }

    private static func formatQuotedPersonInstruction(
        userNumber: Int,
        senderName: String?,
        isAnswer: Bool,
        text: String
    ) -> String {
        let qualifier: String
        if let senderName, !senderName.isEmpty {
            qualifier = isAnswer
                ? "Quoted person answer via \"\(senderName)\""
                : "Quoted via \"\(senderName)\""
        } else {
            qualifier = isAnswer ? "Quoted person answer" : "Quoted"
        }
        return "[User #\(userNumber) (\(qualifier))]\n\(ContextBundleStructure.escaped(text))"
    }

    private static func formatRecentMessage(_ message: NormalizedMessage) -> String {
        let text = ContextBundleStructure.escaped(message.text)
        switch message.kind {
        case .person:
            return "**User:**\n\(text)"
        case .quotedPerson:
            return "**User:**\n\(text)"
        case let .delegatedParent(_, senderName):
            let label = senderName.map { "**Delegated from \"\($0)\":**" } ?? "**Delegated from parent task:**"
            return "\(label)\n\(text)"
        case let .taskReport(senderName):
            let label = senderName.map { "**Task Message (\"\($0)\"):**" } ?? "**Task Message:**"
            return "\(label)\n\(text)"
        case let .externalAgent(senderName):
            let label = senderName.map { "**External Agent (\"\($0)\"):**" } ?? "**External Agent:**"
            return "\(label)\n\(text)"
        case let .scheduledTask(name):
            let label = name.map { "**Scheduled Task (\"\($0)\"):**" } ?? "**Scheduled Task:**"
            return "\(label)\n\(text)"
        case let .taskNotification(status):
            let label = status.map { "**Task Notification (\($0)):**" } ?? "**Task Notification:**"
            return "\(label)\n\(text)"
        case let .agent(role):
            let label = role == "assistant-plan" ? "**Assistant (Plan):**" : "**Assistant:**"
            return "\(label)\n\(text)"
        }
    }
}
