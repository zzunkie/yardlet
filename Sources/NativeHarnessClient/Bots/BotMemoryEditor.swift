import Foundation

struct BotMemoryNotice: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable { case remembered, updated, awaitingConfirmation, forgotten }
    enum KeptElsewhere: String, Equatable, Sendable { case conversationArchive, providerHistory }

    var kind: Kind
    var memoryID: String
    var text: String
    var batchID: String
    var origin: BotSourceRef?
    var keptElsewhere: [KeptElsewhere] = []
}

enum BotMemoryRefusal: Equatable, Sendable {
    case empty
    case tooLong
    case secret
    case overBudget(tokens: Int)
    case forgotten(BotMemory)
    case notFound(String)
    case notFromThisTurn
    case awaitingConfirmation
}

enum BotMemoryWrite: Equatable, Sendable {
    case saved(BotMemory, similar: [BotMemory], notice: BotMemoryNotice?)
    case similarFound([BotMemory])
    case unchanged(BotMemory)
    case refused(BotMemoryRefusal)
}

struct BotMemoryEditor: Sendable {
    let store: BotStateStore
    let botID: String

    func visible() throws -> [BotMemory] {
        try store.memories(forBot: botID, includingForgotten: true)
    }

    func active() throws -> [BotMemory] {
        try store.memories(forBot: botID).filter { $0.status == .active }
    }

    func add(_ text: String, scope: BotMemoryScope, provenance: BotMemoryProvenance, source: BotSourceRef?,
             anyway: Bool = false, batchID: String? = nil) throws -> BotMemoryWrite {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let refusal = check(text) { return .refused(refusal) }
        let memories = try visible()
        let key = BotMemoryText.normalizedKey(text)
        if let same = memories.first(where: { $0.status != .forgotten && $0.normalizedKey == key && $0.scope == scope }) {
            return same.status == .active ? .unchanged(same) : .refused(.awaitingConfirmation)
        }
        let overriding = anyway && provenance == .person
        if !overriding, let forgotten = BotMemorySimilarity.forgottenMatch(for: text, among: memories) {
            return .refused(.forgotten(forgotten))
        }
        let similar = BotMemorySimilarity.similar(to: text, among: memories)
        if !anyway, !similar.isEmpty { return .similarFound(similar) }
        if let total = BotMemoryBudget.overflow(adding: text, in: memories) { return .refused(.overBudget(tokens: total)) }
        let batch = batchID ?? UUID().uuidString
        let memory: BotMemory
        do {
            memory = try store.remember(text, scope: scope, botID: botID, provenance: provenance, source: source,
                                        batchID: batch, overridingForgotten: overriding)
        } catch let BotStateStoreError.forgotten(id) {
            guard let forgotten = try store.memory(id) else { throw BotStateStoreError.forgotten(id) }
            return .refused(.forgotten(forgotten))
        }
        let kind: BotMemoryNotice.Kind? = switch memory.status {
        case .pendingConfirmation: .awaitingConfirmation
        case .active: provenance == .person ? .remembered : nil
        case .forgotten: nil
        }
        return .saved(memory, similar: similar, notice: kind.map { notice($0, memory, batch: batch) })
    }

    func update(_ id: String, to text: String, provenance: BotMemoryProvenance,
                batchID: String? = nil) throws -> BotMemoryWrite {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let refusal = check(text) { return .refused(refusal) }
        let memories = try visible()
        guard let memory = memories.first(where: { $0.id == id && $0.status == .active }) else {
            return .refused(.notFound(id))
        }
        guard mayChange(memory, provenance: provenance) else { return .refused(.notFromThisTurn) }
        if memory.text == text { return .unchanged(memory) }
        if let forgotten = BotMemorySimilarity.forgottenMatch(for: text, among: memories.filter { $0.id != id }) {
            return .refused(.forgotten(forgotten))
        }
        if let total = BotMemoryBudget.overflow(adding: text, replacing: id, in: memories) {
            return .refused(.overBudget(tokens: total))
        }
        let batch = batchID ?? UUID().uuidString
        let updated: BotMemory
        do {
            updated = try store.updateMemory(id, text: text, batchID: batch)
        } catch BotStateStoreError.forgotten {
            return .refused(.forgotten(memory))
        }
        let similar = BotMemorySimilarity.similar(to: text, among: memories, excluding: id)
        return .saved(updated, similar: similar,
                      notice: provenance == .person ? notice(.updated, updated, batch: batch) : nil)
    }

    func forget(_ id: String, provenance: BotMemoryProvenance, batchID: String? = nil) throws -> BotMemoryWrite {
        guard let memory = try active().first(where: { $0.id == id }) else {
            return .refused(.notFound(id))
        }
        guard mayChange(memory, provenance: provenance) else { return .refused(.notFromThisTurn) }
        let batch = batchID ?? UUID().uuidString
        let forgotten = try store.forgetMemory(id, batchID: batch)
        var made = notice(.forgotten, forgotten, batch: batch)
        made.keptElsewhere = [.conversationArchive, .providerHistory]
        return .saved(forgotten, similar: [], notice: made)
    }

    func undo(_ notice: BotMemoryNotice) throws {
        try store.undoMemoryBatch(notice.batchID)
    }

    func confirm(_ id: String) throws -> BotMemory {
        try store.confirmMemory(id)
    }

    private func check(_ text: String) -> BotMemoryRefusal? {
        if text.isEmpty || BotMemoryText.normalizedKey(text).isEmpty { return .empty }
        if text.count > BotLimits.memoryLineCharacters { return .tooLong }
        return BotMemorySecrets.holdsSecret(text) ? .secret : nil
    }

    private func mayChange(_ memory: BotMemory, provenance: BotMemoryProvenance) -> Bool {
        switch provenance {
        case .person: true
        case .botInference: memory.scope == .currentState
        case .external: false
        }
    }

    private func notice(_ kind: BotMemoryNotice.Kind, _ memory: BotMemory, batch: String) -> BotMemoryNotice {
        BotMemoryNotice(kind: kind, memoryID: memory.id, text: memory.text, batchID: batch, origin: memory.source)
    }
}
