import Foundation

final class ConversationLatestRequest {
    private var turnID: String?
    private var firstTurnID: String?
    private var key: String?

    func id(firstTurnID: String?, latestTurnID: String?, holds: (String) -> Bool,
            isRenamed: (String, String) -> Bool) -> String? {
        let previousFirst = self.firstTurnID
        self.firstTurnID = firstTurnID
        guard latestTurnID != turnID else { return key }
        defer { turnID = latestTurnID }
        if let previous = turnID, let latestTurnID, key != nil,
           isRenamed(previous, latestTurnID) || !(holds(previous) || previousFirst.map(holds) == true) {
            return key
        }
        key = latestTurnID
        return key
    }
}

struct ConversationNews {
    private var latest = ConversationLatestRequest()
    private var known: (request: String?, pending: Set<String>)?

    mutating func arrived(in presentation: ConversationPresentation, threadID: String?) -> Bool {
        let anchors = ConversationAnchorResolver(presentation: presentation, threadID: threadID)
        let request = latest.id(
            firstTurnID: presentation.turns.first?.id, latestTurnID: presentation.turns.last?.id,
            holds: { id in presentation.turns.contains { $0.id == id } },
            isRenamed: { anchors.isRenamed($0, as: $1) }
        )
        let pending = presentation.pendingRequestIDs
        defer { known = (request, pending) }
        guard let known else { return false }
        return request != known.request || !pending.isSubset(of: known.pending)
    }
}
