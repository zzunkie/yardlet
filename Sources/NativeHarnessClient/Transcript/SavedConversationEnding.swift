import Foundation

enum SavedConversationEnding {
    static func kept(from shown: [TranscriptEntry], in saved: [TranscriptEntry], isFailed: Bool) -> [TranscriptEntry] {
        guard let last = shown.last else { return saved }
        let failures = isFailed ? shown.suffix(from: shown.lastIndex { !isError($0) }.map { $0 + 1 } ?? shown.startIndex) : []
        let stoppedAt = last.turnStoppedAt
        guard let endedAt = failures.last?.createdAt ?? stoppedAt else { return saved }
        let asked = shown.last(where: isRequest)
        let newest = saved.lastIndex(where: isRequest)
        if let savedAt = newest.flatMap({ saved[$0].recordedAt }), savedAt > endedAt { return saved }
        let unsaved = asked.flatMap { isUnsaved($0, shown: shown, saved: saved, newest: newest) ? $0 : nil }
        let since = asked?.createdAt.addingTimeInterval(-1) ?? .distantPast
        if unsaved == nil, saved[(newest ?? saved.startIndex)...].contains(where: { tellsEnding($0, since: since) }) { return saved }
        var kept = saved
        if var unsaved {
            kept += unsent(before: unsaved, in: shown).drop { !isRequest($0) || !isUnsaved($0, shown: shown, saved: saved, newest: newest) }
            if !failures.isEmpty { unsaved.isUnsent = true }
            kept.append(unsaved)
        }
        kept += failures
        if let stoppedAt, let end = kept.indices.last { kept[end].turnStoppedAt = stoppedAt }
        return kept
    }

    private static func unsent(before asked: TranscriptEntry, in shown: [TranscriptEntry]) -> ArraySlice<TranscriptEntry> {
        let end = shown.lastIndex { $0.id == asked.id } ?? shown.startIndex
        let start = shown[..<end].lastIndex { !isError($0) && $0.isUnsent != true }.map { $0 + 1 } ?? shown.startIndex
        return shown[start..<end]
    }

    private static func isUnsaved(_ asked: TranscriptEntry, shown: [TranscriptEntry], saved: [TranscriptEntry],
                                  newest: Int?) -> Bool {
        guard asked.origin != .provider else { return false }
        let earliest = asked.createdAt.addingTimeInterval(-1)
        guard let newest else { return saved.last.map { $0.recordedAt.map { $0 < earliest } ?? false } ?? true }
        guard let savedAt = saved[newest].recordedAt, savedAt < earliest else { return false }
        guard words(of: saved[newest]) == words(of: asked) else { return true }
        return shown.contains {
            $0.id != asked.id && words(of: $0) == words(of: asked) && $0.createdAt <= savedAt.addingTimeInterval(1)
        }
    }

    private static func isRequest(_ entry: TranscriptEntry) -> Bool { words(of: entry) != nil }

    private static func words(of entry: TranscriptEntry) -> String? {
        guard case let .user(text, _) = entry.content else { return nil }
        return SentContext.words(in: text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isError(_ entry: TranscriptEntry) -> Bool {
        if case .error = entry.content { true } else { false }
    }

    private static func tellsEnding(_ entry: TranscriptEntry, since date: Date) -> Bool {
        if let stoppedAt = entry.turnStoppedAt { return stoppedAt >= date }
        switch entry.content {
        case .error, .usageLimit: return entry.recordedAt.map { $0 >= date } ?? true
        default: return false
        }
    }
}
