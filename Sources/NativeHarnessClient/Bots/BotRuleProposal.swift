import Foundation

struct BotRuleEdits: Equatable, Sendable {
    var job: String?
    var schedules: [BotTrigger]?
    var access: [String: BotAccessGrant]?
    var speaksFirst: BotSpeaksFirst?

    var isEmpty: Bool { job == nil && schedules == nil && access == nil && speaksFirst == nil }

    static func access(from entries: [String]) -> [String: BotAccessGrant]? {
        var access: [String: BotAccessGrant] = [:]
        for entry in entries {
            let parts = entry.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let first = parts.first, let kind = BotAccessKind(rawValue: first.lowercased()) else { return nil }
            var grant = access[kind.rawValue] ?? .nothing
            if parts.count == 2, !parts[1].isEmpty {
                grant.names.insert(parts[1])
            } else {
                grant = .all
            }
            access[kind.rawValue] = grant.isAll ? .all : grant
        }
        return access
    }
}

struct BotRuleProposal: Equatable, Sendable, Identifiable {
    enum Part: String, CaseIterable, Equatable, Sendable {
        case job, name, look, schedules, events, access, speaksFirst, agent, device, sendByWord, memoryCleanup, other
    }

    var id = UUID().uuidString
    var botID: String
    var active: BotDefinitionDocument
    var beforeInstructions: String
    var candidate: BotDefinitionDocument
    var instructions: String
    var change: BotDefinitionChange
    var fromFile = false

    var before: BotDefinition { active.definition }

    var parts: [Part] {
        Part.allCases.filter { differs($0) || widens($0) }
    }

    var needsApproval: Bool { change.needsApproval }

    var addedAccess: [String] {
        change.widenings.compactMap { if case let .access(kind) = $0 { kind } else { nil } }
    }

    var otherFields: [String] {
        change.changedFields.filter {
            !BotDefinitionChangeClassifier.knownFields.contains($0) && !$0.hasPrefix("access.")
                && $0 != BotDefinitionFiles.instructions && $0 != "new bot"
        }
    }

    func widenings(_ part: Part) -> [BotDefinitionChange.Widening] {
        change.widenings.filter { Self.part(of: $0) == part }
    }

    func widens(_ part: Part) -> Bool { !widenings(part).isEmpty }

    func differs(_ part: Part) -> Bool {
        let after = candidate.definition
        switch part {
        case .job: return beforeInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
            != instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        case .name: return before.name != after.name
        case .look: return before.look != after.look
        case .schedules: return Self.keys(before.schedules) != Self.keys(after.schedules)
        case .events: return Self.keys(before.events) != Self.keys(after.events)
        case .access: return before.access != after.access
        case .speaksFirst: return before.speaksFirst != after.speaksFirst
        case .agent: return before.agent != after.agent
        case .device: return before.device != after.device
        case .sendByWord: return before.sendByWord != after.sendByWord
        case .memoryCleanup: return before.memoryCleanup != after.memoryCleanup
        case .other: return !otherFields.isEmpty
        }
    }

    var safeParts: [Part] {
        narrowed.map { narrowed in Part.allCases.filter { narrowed.differs($0) } } ?? []
    }

    var narrowed: BotRuleProposal? {
        guard needsApproval else { return nil }
        var result = candidate
        let base = active
        for widening in change.widenings {
            switch widening {
            case .newBot: return nil
            case let .access(kind): result.update { $0.access[kind] = base.definition.access[kind] }
            case .schedule: result.update { $0.schedules = base.definition.schedules }
            case .event: result.update { $0.events = base.definition.events }
            case .agent: result.update { $0.agent = base.definition.agent }
            case .device: result.update { $0.device = base.definition.device }
            case .sendByWord: result.update { $0.sendByWord = base.definition.sendByWord }
            case .memoryCleanup:
                result.update { $0.memoryCleanup = base.definition.memoryCleanup }
                result.root.set("memory_cleanup", base.root["memory_cleanup"])
            case let .otherField(key):
                result.root.set(key, base.root[key])
            }
        }
        let narrowedChange = BotDefinitionChangeClassifier.classify(from: active, instructions: beforeInstructions,
                                                                    to: result, instructions: instructions)
        guard !narrowedChange.needsApproval, !narrowedChange.isEmpty else { return nil }
        return BotRuleProposal(id: id, botID: botID, active: active, beforeInstructions: beforeInstructions,
                               candidate: result, instructions: instructions, change: narrowedChange, fromFile: fromFile)
    }

    private static func keys(_ triggers: [BotTrigger]) -> [String] {
        triggers.map { "\($0.isEnabled)|\($0.contentKey)" }
    }

    private static func part(of widening: BotDefinitionChange.Widening) -> Part? {
        switch widening {
        case .newBot: nil
        case .access: .access
        case .schedule: .schedules
        case .event: .events
        case .agent: .agent
        case .device: .device
        case .sendByWord: .sendByWord
        case .memoryCleanup: .memoryCleanup
        case .otherField: .other
        }
    }

    static func make(botID: String, active: BotDefinitionDocument, instructions: String,
                     edits: BotRuleEdits) -> BotRuleProposal? {
        guard !edits.isEmpty else { return nil }
        var candidate = active
        candidate.update { definition in
            if let schedules = edits.schedules { definition.schedules = schedules }
            if let access = edits.access { definition.access = access }
            if let speaksFirst = edits.speaksFirst { definition.speaksFirst = speaksFirst }
        }
        let newInstructions = edits.job ?? instructions
        let change = BotDefinitionChangeClassifier.classify(from: active, instructions: instructions,
                                                            to: candidate, instructions: newInstructions)
        guard !change.isEmpty else { return nil }
        return BotRuleProposal(botID: botID, active: active, beforeInstructions: instructions,
                               candidate: candidate, instructions: newInstructions, change: change)
    }

    static func pending(_ pending: BotPendingDefinition, active: BotActiveDefinition) -> BotRuleProposal? {
        guard case let .success(candidate) = BotDefinitionDocument.parse(pending.snapshot.definitionText) else { return nil }
        return BotRuleProposal(id: "pending-" + pending.snapshot.contentHash, botID: pending.botID,
                               active: active.document, beforeInstructions: active.instructions, candidate: candidate,
                               instructions: pending.snapshot.instructions, change: pending.change, fromFile: true)
    }
}

extension BotTrigger {
    static func proposed(name: String?, when: String, task: String?, replacing earlier: [BotTrigger]) -> BotTrigger {
        let kept = earlier.first { name != nil && $0.name == name }
        return BotTrigger(name: name, when: when, task: task, isEnabled: true,
                          node: kept?.node ?? BotYAMLNode(value: .map([]))).turnedOnByPerson
    }

    var turnedOnByPerson: BotTrigger {
        guard isEnabled else { return self }
        var trigger = self
        if trigger.node.entries == nil { trigger.node = BotYAMLNode(value: .map([])) }
        trigger.node.set("enabled", .bool(true))
        return trigger
    }
}
