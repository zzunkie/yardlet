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
        case job, schedules, access, speaksFirst
    }

    var id = UUID().uuidString
    var botID: String
    var before: BotDefinition
    var beforeInstructions: String
    var candidate: BotDefinitionDocument
    var instructions: String
    var change: BotDefinitionChange
    var fromFile = false

    var parts: [Part] {
        Part.allCases.filter { differs($0) }
    }

    var widensAccess: Bool {
        change.widenings.contains { if case .access = $0 { true } else { false } }
    }

    var addedAccess: [String] {
        change.widenings.compactMap { if case let .access(kind) = $0 { kind } else { nil } }
    }

    func differs(_ part: Part) -> Bool {
        switch part {
        case .job: beforeInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
            != instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        case .schedules: before.schedules.map(\.contentKey) != candidate.definition.schedules.map(\.contentKey)
            || before.schedules.map(\.isEnabled) != candidate.definition.schedules.map(\.isEnabled)
        case .access: before.access != candidate.definition.access
        case .speaksFirst: before.speaksFirst != candidate.definition.speaksFirst
        }
    }

    func keeping(_ kept: Part, from document: BotDefinitionDocument) -> (BotDefinitionDocument, String) {
        var result = candidate
        var instructions = self.instructions
        switch kept {
        case .job: instructions = beforeInstructions
        case .schedules: result.update { $0.schedules = document.definition.schedules }
        case .access: result.update { $0.access = document.definition.access }
        case .speaksFirst: result.update { $0.speaksFirst = document.definition.speaksFirst }
        }
        return (result, instructions)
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
        return BotRuleProposal(botID: botID, before: active.definition, beforeInstructions: instructions,
                               candidate: candidate, instructions: newInstructions, change: change)
    }

    static func pending(_ pending: BotPendingDefinition, active: BotActiveDefinition) -> BotRuleProposal? {
        guard case let .success(candidate) = BotDefinitionDocument.parse(pending.snapshot.definitionText) else { return nil }
        return BotRuleProposal(id: "pending-" + pending.snapshot.contentHash, botID: pending.botID,
                               before: active.definition, beforeInstructions: active.instructions, candidate: candidate,
                               instructions: pending.snapshot.instructions, change: pending.change, fromFile: true)
    }
}

extension BotTrigger {
    static func proposed(name: String?, when: String, task: String?, replacing earlier: [BotTrigger]) -> BotTrigger {
        let kept = earlier.first { name != nil && $0.name == name }
        return BotTrigger(name: name, when: when, task: task, isEnabled: true,
                          node: kept?.node ?? BotYAMLNode(value: .map([])))
    }
}
