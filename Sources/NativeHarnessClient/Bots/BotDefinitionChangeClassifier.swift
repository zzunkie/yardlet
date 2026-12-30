import Foundation

struct BotDefinitionChange: Equatable, Sendable {
    enum Widening: Equatable, Hashable, Sendable {
        case newBot
        case access(String)
        case schedule(String)
        case event(String)
        case agent
        case device
        case sendByWord
        case memoryCleanup
        case otherField(String)
    }

    var changedFields: [String]
    var widenings: [Widening]

    var needsApproval: Bool { !widenings.isEmpty }
    var isEmpty: Bool { changedFields.isEmpty }

    var summary: String {
        changedFields.isEmpty ? "No change" : "Changed " + changedFields.joined(separator: ", ")
    }
}

enum BotDefinitionChangeClassifier {
    static let knownFields: Set<String> = [
        "version", "name", "look", "agent", "device", "access", "speaks_first", "memory_cleanup", "send_by_word",
        "schedules", "events"
    ]

    static func classify(from current: BotDefinitionDocument?, instructions currentInstructions: String?,
                         to candidate: BotDefinitionDocument, instructions candidateInstructions: String) -> BotDefinitionChange {
        var change = classify(from: current?.definition, to: candidate.definition,
                              instructionsChanged: currentInstructions != candidateInstructions)
        guard let current else { return change }
        if BotUnattended.explicitCleanup(candidate.root), candidate.definition.memoryCleanup == .daily,
           !(BotUnattended.explicitCleanup(current.root) && current.definition.memoryCleanup == .daily) {
            if !change.changedFields.contains("memory_cleanup") { change.changedFields.append("memory_cleanup") }
            change.widenings.append(.memoryCleanup)
        }
        let before = otherFields(current.root)
        let after = otherFields(candidate.root)
        for key in Set(before.keys).union(after.keys).sorted() where before[key] != after[key] {
            change.changedFields.append(key)
            if after[key] != nil { change.widenings.append(.otherField(key)) }
        }
        return change
    }

    private static func otherFields(_ root: BotYAMLNode) -> [String: String] {
        Dictionary((root.entries ?? []).filter { !knownFields.contains($0.key) }.map { ($0.key, $0.value.canonical) },
                   uniquingKeysWith: { first, _ in first })
    }

    static func classify(from current: BotDefinition?, to candidate: BotDefinition,
                         instructionsChanged: Bool = false) -> BotDefinitionChange {
        guard let current else {
            return BotDefinitionChange(changedFields: ["new bot"], widenings: [.newBot])
        }
        var fields: [String] = []
        var widenings: [BotDefinitionChange.Widening] = []
        if current.name != candidate.name { fields.append("name") }
        if current.look != candidate.look { fields.append("look") }
        if instructionsChanged { fields.append(BotDefinitionFiles.instructions) }
        if current.agent != candidate.agent {
            fields.append("agent")
            widenings.append(.agent)
        }
        if current.device != candidate.device {
            fields.append("device")
            widenings.append(.device)
        }
        for key in Set(current.access.keys).union(candidate.access.keys).sorted() {
            let before = current.grant(key)
            let after = candidate.grant(key)
            guard before != after else { continue }
            fields.append("access.\(key)")
            if !before.covers(after) { widenings.append(.access(key)) }
        }
        let web = BotAccessKind.web.rawValue
        if !BotAccess(current).opensWebTools, BotAccess(candidate).opensWebTools, !widenings.contains(.access(web)) {
            widenings.append(.access(web))
        }
        if current.speaksFirst != candidate.speaksFirst { fields.append("speaks_first") }
        if current.memoryCleanup != candidate.memoryCleanup { fields.append("memory_cleanup") }
        if current.sendByWord != candidate.sendByWord {
            fields.append("send_by_word")
            if candidate.sendByWord { widenings.append(.sendByWord) }
        }
        if triggerKeys(current.schedules) != triggerKeys(candidate.schedules) { fields.append("schedules") }
        if triggerKeys(current.events) != triggerKeys(candidate.events) { fields.append("events") }
        widenings += newlyEnabled(candidate.schedules, comparedWith: current.schedules).map(BotDefinitionChange.Widening.schedule)
        widenings += newlyEnabled(candidate.events, comparedWith: current.events).map(BotDefinitionChange.Widening.event)
        return BotDefinitionChange(changedFields: fields, widenings: widenings)
    }

    private static func triggerKeys(_ triggers: [BotTrigger]) -> [String] {
        triggers.map { "\($0.isEnabled)|\(BotUnattended.explicitlyOn($0))|\($0.contentKey)" }
    }

    private static func newlyEnabled(_ candidate: [BotTrigger], comparedWith current: [BotTrigger]) -> [String] {
        var approved = current.filter(\.isEnabled)
        var result: [String] = []
        for trigger in candidate where trigger.isEnabled {
            if let index = approved.firstIndex(where: {
                $0.contentKey == trigger.contentKey && (BotUnattended.explicitlyOn($0) || !BotUnattended.explicitlyOn(trigger))
            }) {
                approved.remove(at: index)
            } else {
                result.append(trigger.name ?? trigger.when)
            }
        }
        return result
    }
}
