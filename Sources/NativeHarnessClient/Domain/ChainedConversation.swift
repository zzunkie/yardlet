import Foundation

enum ChainedConversation {
    private static let archiveNamespace = UUID(uuidString: "6F1D2C8E-3B4A-4E59-9C71-2A8B5D0E7F13")!

    static func codexRanges(in chain: TaskSessionChain?) -> [TaskHandoffRange]? { ranges(of: .codex, in: chain) }

    static func ranges(of harness: HarnessKind, in chain: TaskSessionChain?) -> [TaskHandoffRange]? {
        guard let chain, chain.spansHarnesses else { return nil }
        let ranges = chain.entries.filter { $0.harness == harness }.flatMap(\.ranges)
        return ranges.isEmpty ? nil : ranges
    }

    static func archivedRanges(in chain: TaskSessionChain?,
                               otherThan harness: HarnessKind?) -> [(range: TaskHandoffRange, isCodex: Bool)] {
        guard let chain, chain.spansHarnesses else { return [] }
        return chain.entries.filter { $0.harness != harness }.flatMap { entry in
            entry.ranges.map { (range: $0, isCodex: entry.harness == .codex) }
        }
    }

    static func otherHarness(in chain: TaskSessionChain?) -> HarnessKind? {
        chain?.entries.filter { $0.harness != .codex }.max { $0.lastUsedAt < $1.lastUsedAt }?.harness
    }

    static func otherHarnessEntries(_ entries: [TranscriptEntry], codexRanges: [TaskHandoffRange],
                                    codexIDs: Set<UUID>) -> [TranscriptEntry] {
        entries.filter { entry in
            !codexIDs.contains(entry.id) && !codexRanges.contains { $0.contains(entry.createdAt) }
        }
    }

    static func codexTime(_ date: Date, startingAt starts: [Date]) -> Date {
        starts.first { start in
            date < start && date >= Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))
        } ?? date
    }

    static func codexEntries(_ entries: [TranscriptEntry], in ranges: [TaskHandoffRange]?) -> [TranscriptEntry] {
        guard let starts = ranges?.map(\.startedAt), !starts.isEmpty else { return entries }
        return entries.map { entry in
            let time = codexTime(entry.createdAt, startingAt: starts)
            return time == entry.createdAt ? entry : entry.made(at: time)
        }
    }

    static func snapshot(codex: [TranscriptEntry], keeping transcript: [TranscriptEntry],
                         codexRanges ranges: [TaskHandoffRange]?) -> [TranscriptEntry] {
        let others = ranges.map { otherHarnessEntries(transcript, codexRanges: $0, codexIDs: Set(codex.map(\.id))) } ?? []
        return merged(others, codexEntries(codex, in: ranges))
    }

    static func merged(_ others: [TranscriptEntry], _ entries: [TranscriptEntry]) -> [TranscriptEntry] {
        guard !others.isEmpty else { return entries }
        let shown = Set(entries.map(\.id))
        guard others.contains(where: { !shown.contains($0.id) }) else { return entries }
        var knownTimeByID: [UUID: Date] = [:]
        for entry in entries + others where entry.createdAt != TranscriptEntry.unrecordedTime {
            if knownTimeByID[entry.id] == nil { knownTimeByID[entry.id] = entry.createdAt }
        }
        let added = zip(places(others, knownTimeByID), others).filter { !shown.contains($0.1.id) }
            .enumerated().map { (place: $0.element.0, list: 0, order: $0.offset, entry: $0.element.1) }
        let kept = zip(places(entries, knownTimeByID), entries)
            .enumerated().map { (place: $0.element.0, list: 1, order: $0.offset, entry: $0.element.1) }
        return (added + kept)
            .sorted { ($0.place.anchor, $0.place.offset, $0.list, $0.order) < ($1.place.anchor, $1.place.offset, $1.list, $1.order) }
            .map(\.entry)
    }

    private static func places(_ entries: [TranscriptEntry],
                               _ knownTimeByID: [UUID: Date]) -> [(anchor: Date, offset: Int)] {
        let times = entries.map { knownTimeByID[$0.id] }
        guard let first = times.firstIndex(where: { $0 != nil }), let firstTime = times[first] else {
            return entries.indices.map { (TranscriptEntry.unrecordedTime, $0 + 1) }
        }
        var anchor = firstTime
        var offset = 0
        return times.enumerated().map { index, time in
            if index < first { return (firstTime, index - first) }
            if let time {
                anchor = time
                offset = 0
            } else {
                offset += 1
            }
            return (anchor, offset)
        }
    }

    static func archivedEntries(_ items: [ConversationArchiveItem],
                                in ranges: [(range: TaskHandoffRange, isCodex: Bool)]) -> [TranscriptEntry] {
        guard !ranges.isEmpty else { return [] }
        var firstSequence: [String: Int64] = [:]
        for item in items { firstSequence[item.itemKey] = min(firstSequence[item.itemKey] ?? item.sequence, item.sequence) }
        return ContextBundleBuilder.activeArchiveItems(from: items).compactMap { item in
            let sequence = firstSequence[item.itemKey] ?? item.sequence
            guard let held = ranges.first(where: { $0.range.holds(sequence) }), let entry = entry(from: item) else { return nil }
            guard held.isCodex else { return entry }
            let time = codexTime(entry.createdAt, startingAt: [held.range.startedAt])
            return time == entry.createdAt ? entry : entry.made(at: time)
        }
    }

    static func entry(from item: ConversationArchiveItem) -> TranscriptEntry? {
        let id = UUID(uuidString: item.itemKey) ?? NameBasedUUID.make(namespace: archiveNamespace, name: item.itemKey)
        let text = item.payload.text ?? ""
        switch item.kind {
        case .userMessage:
            let images = (item.payload.attachments ?? []).compactMap { attachment -> TranscriptImageAttachment? in
                guard let location = attachment.location, location.hasPrefix("/") else { return nil }
                return TranscriptImageAttachment(url: URL(filePath: location), name: attachment.name)
            }
            let metadata = item.payload.metadata
            return TranscriptEntry(id: id, createdAt: item.timestamp, content: .user(text: text, images: images.isEmpty ? nil : images),
                                   joinsRunningTurn: metadata?["joinsRunningTurn"] == "true" ? true : nil,
                                   origin: metadata?["origin"].flatMap(TranscriptRequestOrigin.init(rawValue:)))
        case .assistantMessage:
            guard !text.isEmpty else { return nil }
            return TranscriptEntry(id: id, createdAt: item.timestamp, content: .assistant(text: text, isStreaming: false))
        default:
            return nil
        }
    }
}
