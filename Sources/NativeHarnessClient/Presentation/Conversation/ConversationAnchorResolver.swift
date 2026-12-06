import Foundation

struct ConversationAnchorResolver {
    struct Anchor: Equatable, Sendable {
        let turnID: String
        let keepsFraction: Bool
    }

    let presentation: ConversationPresentation
    let threadID: String?

    func anchor(for id: String) -> Anchor? {
        let turns = presentation.turns
        if turns.contains(where: { $0.id == id }) { return Anchor(turnID: id, keepsFraction: true) }
        if let turnID = ConversationTurnRows.turnID(ofPart: id), turns.contains(where: { $0.id == turnID }) {
            return Anchor(turnID: turnID, keepsFraction: false)
        }
        if let turn = turns.first(where: { Self.holdsEntry(id, in: $0) }) {
            return Anchor(turnID: turn.id, keepsFraction: false)
        }
        guard let threadID else { return nil }
        let opening = CodexTranscriptSnapshotProjection.turnEntryID(threadID: threadID, turnID: id).uuidString
        if turns.contains(where: { $0.id == opening }) { return Anchor(turnID: opening, keepsFraction: true) }
        guard UUID(uuidString: id) != nil else { return nil }
        for turn in turns where CodexTranscriptSnapshotProjection.turnEntryID(threadID: threadID, turnID: turn.id)
            .uuidString == id {
            return Anchor(turnID: turn.id, keepsFraction: true)
        }
        for turn in turns {
            if CodexTranscriptSnapshotProjection.errorEntryID(threadID: threadID, turnID: turn.id).uuidString == id {
                return Anchor(turnID: turn.id, keepsFraction: false)
            }
            for item in Self.items(of: turn) {
                guard case let .codex(codexItem, _) = item.source else { continue }
                let name = CodexTranscriptSnapshotProjection.itemEntryID(
                    threadID: threadID, turnID: turn.id, itemID: codexItem.id
                )
                if name.uuidString == id { return Anchor(turnID: turn.id, keepsFraction: false) }
            }
        }
        return nil
    }

    func resolve(_ bookmark: TranscriptReadingBookmark) -> TranscriptReadingBookmark? {
        guard !bookmark.followsLatest else { return bookmark }
        guard let id = bookmark.anchorID, let anchor = anchor(for: id) else { return nil }
        return TranscriptReadingBookmark(
            anchorID: anchor.turnID, fraction: anchor.keepsFraction ? bookmark.fraction : 0, followsLatest: false
        )
    }

    func startingBookmark(
        saved: TranscriptReadingBookmark, earlier: TranscriptReadingBookmark?
    ) -> TranscriptReadingBookmark {
        if !saved.followsLatest { return resolve(saved) ?? saved }
        if let earlier, !earlier.followsLatest, let resolved = resolve(earlier) { return resolved }
        return saved
    }

    func isRenamed(_ oldTurnID: String, as newTurnID: String) -> Bool {
        guard oldTurnID != newTurnID, !presentation.turns.contains(where: { $0.id == oldTurnID }) else { return false }
        return anchor(for: oldTurnID)?.turnID == newTurnID
    }

    private static func items(of turn: ConversationTurn) -> [ConversationItem] {
        turn.prompt + turn.notices + turn.work + turn.answers
    }

    private static func holdsEntry(_ id: String, in turn: ConversationTurn) -> Bool {
        if items(of: turn).contains(where: { $0.id == id }) { return true }
        if turn.requests.contains(where: { request in
            if case let .transcript(entry) = request.source { return entry.id.uuidString == id }
            return false
        }) { return true }
        if case let .transcript(entry)? = turn.plan?.source, entry.id.uuidString == id { return true }
        switch turn.outcome {
        case let .error(error)?: return error.entryID?.uuidString == id
        case let .usageLimit(_, entryID)?: return entryID.uuidString == id
        case nil: return false
        }
    }
}
