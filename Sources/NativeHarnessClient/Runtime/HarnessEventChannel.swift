import Foundation

struct HarnessEventChannel: Sendable {
    let historyLimit: Int
    private var sessions: [UUID: Session] = [:]

    init(historyLimit: Int = 500) {
        precondition(historyLimit > 0, "A late subscriber needs at least one kept event")
        self.historyLimit = historyLimit
    }

    @discardableResult
    mutating func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawProviderEvent: Data? = nil
    ) -> HarnessEventEnvelope {
        let limit = historyLimit
        return sessions[localSessionID, default: Session()].emit(
            payload, localSessionID: localSessionID, rawProviderEvent: rawProviderEvent, historyLimit: limit
        )
    }

    @discardableResult
    mutating func emit(
        for localSessionID: UUID,
        projecting project: (_ sequence: UInt64) -> HarnessEventEnvelope?
    ) -> HarnessEventEnvelope? {
        let sequence = sessions[localSessionID, default: Session()].takeSequence()
        guard let envelope = project(sequence) else { return nil }
        assert(
            envelope.localSessionID == localSessionID && envelope.sequence == sequence,
            "A projected event carries its session and the number it was given"
        )
        sessions[localSessionID]?.keep(envelope, historyLimit: historyLimit)
        return envelope
    }

    mutating func subscribe(to localSessionID: UUID) -> AsyncStream<HarnessEventEnvelope> {
        let stream = AsyncStream<HarnessEventEnvelope>.makeStream()
        for event in replay(for: localSessionID) {
            stream.continuation.yield(event)
        }
        sessions[localSessionID]?.markAllTold()
        sessions[localSessionID, default: Session()].replaceSubscriber(with: stream.continuation)
        return stream.stream
    }

    mutating func finish(_ localSessionID: UUID) {
        sessions[localSessionID]?.finishSubscriber()
    }

    mutating func close(_ localSessionID: UUID) {
        sessions.removeValue(forKey: localSessionID)?.subscriber?.finish()
    }

    func replay(for localSessionID: UUID) -> [HarnessEventEnvelope] {
        guard let kept = sessions[localSessionID]?.kept else { return [] }
        return kept.count > historyLimit ? Array(kept.suffix(historyLimit)) : kept
    }

    private struct Session: Sendable {
        var nextSequence: UInt64 = 0
        var kept: [HarnessEventEnvelope] = []
        var subscriber: AsyncStream<HarnessEventEnvelope>.Continuation?

        mutating func takeSequence() -> UInt64 {
            defer { nextSequence += 1 }
            return nextSequence
        }

        mutating func emit(
            _ payload: HarnessEventPayload,
            localSessionID: UUID,
            rawProviderEvent: Data?,
            historyLimit: Int
        ) -> HarnessEventEnvelope {
            let envelope = HarnessEventEnvelope(
                localSessionID: localSessionID,
                sequence: takeSequence(),
                payload: payload,
                rawProviderEvent: rawProviderEvent
            )
            keep(envelope, historyLimit: historyLimit)
            return envelope
        }

        mutating func keep(_ envelope: HarnessEventEnvelope, historyLimit: Int) {
            let isTold = subscriber?.tells(envelope) == true
            kept.append(isTold ? envelope.onceTold : envelope)
            if kept.count > historyLimit + historyLimit / 4 {
                kept.removeFirst(kept.count - historyLimit)
            }
        }

        mutating func markAllTold() {
            kept = kept.map(\.onceTold)
        }

        mutating func replaceSubscriber(with continuation: AsyncStream<HarnessEventEnvelope>.Continuation) {
            subscriber?.finish()
            subscriber = continuation
        }

        mutating func finishSubscriber() {
            subscriber?.finish()
            subscriber = nil
        }
    }
}
