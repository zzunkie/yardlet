import Foundation

struct BotTurnContext: Equatable, Sendable {
    var workID: String
    var kind: BotWork.Kind
    var source: BotSourceRef?
    var readExternalContent: Bool
    var chainID: String?
    var notices: [BotMemoryNotice] = []

    var provenance: BotMemoryProvenance {
        if readExternalContent { return .external }
        return kind == .person ? .person : .botInference
    }
}

final class BotTurnContexts: @unchecked Sendable {
    static let shared = BotTurnContexts()

    private let lock = NSLock()
    private var turns: [String: BotTurnContext] = [:]

    func begin(_ work: BotWork, botID: String, source: BotSourceRef?) {
        lock.withLock {
            turns[botID] = BotTurnContext(workID: work.id, kind: work.kind, source: source,
                                          readExternalContent: work.readsExternalContent,
                                          chainID: work.chainID ?? (work.kind == .person ? "bot:" + botID : nil))
        }
    }

    @discardableResult
    func end(botID: String) -> BotTurnContext? {
        lock.withLock { turns.removeValue(forKey: botID) }
    }

    func current(botID: String) -> BotTurnContext? {
        lock.withLock { turns[botID] }
    }

    func noteExternalContent(botID: String) {
        lock.withLock { turns[botID]?.readExternalContent = true }
    }

    func add(_ notice: BotMemoryNotice, botID: String) {
        lock.withLock { turns[botID]?.notices.append(notice) }
    }
}
