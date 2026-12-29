import Foundation

extension Array {
    mutating func appendKeepingLast(_ element: Element, limit: Int) {
        append(element)
        if count > limit { removeFirst(count - limit) }
    }
}

extension AsyncStream.Continuation where Element: Sendable {
    func tells(_ element: Element) -> Bool {
        if case .enqueued = yield(element) { true } else { false }
    }
}

extension HarnessProtocolEventEnvelope {
    var isCodexPresentationSnapshot: Bool {
        isCodexPresentationEvent(HarnessProtocolCodexPresentationEvent.updated)
    }

    var isCodexPresentationPatch: Bool {
        isCodexPresentationEvent(HarnessProtocolCodexPresentationEvent.patched)
    }

    private func isCodexPresentationEvent(_ name: String) -> Bool {
        payload.kind == .extension
            && payload.extensionEvent?.namespace == "yardlet.codex"
            && payload.extensionEvent?.name == name
    }

    var supersededCodexPresentationSnapshot: HarnessProtocolEventEnvelope {
        HarnessProtocolEventEnvelope(
            id: id,
            localSessionID: localSessionID,
            timestamp: timestamp,
            sequence: sequence,
            payload: .extensionEvent(HarnessProtocolExtensionEvent(
                namespace: "yardlet.codex",
                name: HarnessProtocolCodexPresentationEvent.superseded,
                payload: .null
            ))
        )
    }
}

struct HarnessProtocolEventHistory: Sendable {
    let limit: Int
    private var storage: [HarnessProtocolEventEnvelope] = []
    private var snapshotIndex: Int?
    private var patchIndices: [Int] = []

    static let presentationPatchLimit = 64

    init(limit: Int = 500) {
        self.limit = limit
    }

    var events: [HarnessProtocolEventEnvelope] {
        storage.count > limit ? Array(storage.suffix(limit)) : storage
    }

    mutating func markAllTold() {
        storage = storage.map(\.onceTold)
    }

    mutating func append(_ event: HarnessProtocolEventEnvelope) {
        if event.isCodexPresentationSnapshot {
            for index in [snapshotIndex].compactMap({ $0 }) + patchIndices {
                storage[index] = storage[index].supersededCodexPresentationSnapshot
            }
            patchIndices.removeAll()
            snapshotIndex = storage.count
        } else if event.isCodexPresentationPatch {
            patchIndices.append(storage.count)
        }
        storage.append(event)
        if patchIndices.count > Self.presentationPatchLimit {
            for index in [snapshotIndex].compactMap({ $0 }) + [patchIndices.removeFirst()] {
                storage[index] = storage[index].supersededCodexPresentationSnapshot
            }
            snapshotIndex = nil
        }
        guard storage.count > limit + limit / 4 else { return }
        let overflow = storage.count - limit
        storage.removeFirst(overflow)
        snapshotIndex = snapshotIndex.flatMap { $0 >= overflow ? $0 - overflow : nil }
        patchIndices = patchIndices.compactMap { $0 >= overflow ? $0 - overflow : nil }
    }
}
