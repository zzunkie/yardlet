import Foundation

enum HarnessSwitchContext {
    static let source = "handoff"
    static let deltaSource = "handoff-delta"

    static func begins(_ text: String) -> Bool {
        YardletContextEnvelope.parse(text).map { [source, deltaSource].contains($0.envelope.source) } ?? false
    }

    static func bundle(
        archive: [ConversationArchiveItem], nativeTurns: [TranscriptEntry], returningAfter boundary: TaskArchiveBoundary?,
        changedFiles: [String], configuration: ContextBundleConfiguration = .default
    ) -> ContextBundle {
        let items = archive + projected(nativeTurns, after: archive)
        if let boundary {
            return ContextBundleBuilder.buildDelta(from: items, afterSequence: boundary.sequence,
                                                   additionalChangedFiles: changedFiles, configuration: configuration)
        }
        return ContextBundleBuilder.build(from: items, additionalChangedFiles: changedFiles, configuration: configuration)
    }

    static func envelope(_ bundle: ContextBundle, isReturn: Bool, from harness: HarnessKind) -> YardletContextEnvelope {
        guard !bundle.isEmpty else { return YardletContextEnvelope(source: isReturn ? deltaSource : source, sections: []) }
        let title = isReturn
            ? "What happened while \(harness.displayName) worked on this task"
            : "The conversation so far, carried over from \(harness.displayName)"
        return YardletContextEnvelope(source: isReturn ? deltaSource : source,
                                      sections: [.init(id: "handoff", title: title, body: bundle.renderedText)])
    }

    static func projected(_ entries: [TranscriptEntry], after archive: [ConversationArchiveItem]) -> [ConversationArchiveItem] {
        guard !entries.isEmpty else { return [] }
        let taskID = archive.first?.taskID ?? UUID()
        var sequence = archive.map(\.sequence).max() ?? 0
        var order = archive.map(\.orderKey).max() ?? 0
        var position = archive.map(\.position).max() ?? -1
        let known = Set(archive.map(\.itemKey))
        return ConversationArchiveProjection.records(from: entries).filter { !known.contains($0.itemKey) }.map { record in
            sequence += 1
            order += 1
            position += 1
            return ConversationArchiveItem(sequence: sequence, taskID: taskID, itemKey: record.itemKey, version: 1,
                                           orderKey: order, position: position, kind: record.kind,
                                           timestamp: record.timestamp, isFinal: true, payload: record.payload)
        }
    }

    static func boundary(of archive: [ConversationArchiveItem]) -> TaskArchiveBoundary {
        guard let last = archive.max(by: { $0.sequence < $1.sequence }) else { return .start }
        return TaskArchiveBoundary(sequence: last.sequence,
                                   itemKey: ContextBundleBuilder.activeArchiveItems(from: archive).last?.itemKey)
    }
}
