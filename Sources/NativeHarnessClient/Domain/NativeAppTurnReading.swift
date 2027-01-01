import Foundation

enum NativeAppTurnReading: String, Equatable, Sendable {
    case providerFile
    case threadRead
    case sessionReplay
    case sessionExport
    case none

    static func of(_ harness: HarnessKind) -> Self {
        switch harness {
        case .claudeCode, .antigravityCLI, .pi: .providerFile
        case .codex: .threadRead
        case .museCode: .sessionExport
        case .cursorAgent: .none
        default: ACPSessionHistory.reads(harness) ? .sessionReplay : .none
        }
    }

    static func readsNativeAppTurns(_ harness: HarnessKind) -> Bool {
        of(harness) != .none
    }

    static func extends(_ shown: [TranscriptEntry], with native: [TranscriptEntry]) -> Bool {
        !native.isEmpty
            && SwitchDeliveryCheck.requestCount(native) > SwitchDeliveryCheck.requestCount(shown)
    }

    static func addedTurns(native: [TranscriptEntry], shown: [TranscriptEntry], archivedRequests: Int = 0,
                           nativeIsComplete: Bool = true) -> [TranscriptEntry] {
        guard nativeIsComplete else { return afterLastShownRequest(native: native, shown: shown) }
        let known = max(SwitchDeliveryCheck.requestCount(shown), archivedRequests, requestsKnown(native: native, shown: shown))
        var requests = 0
        guard let start = native.firstIndex(where: { entry in
            guard case .user = entry.content else { return false }
            requests += 1
            return requests > known
        }) else { return [] }
        return Array(native[start...])
    }

    private static func requestsKnown(native: [TranscriptEntry], shown: [TranscriptEntry]) -> Int {
        let ids = Set(shown.map(\.id))
        guard let last = native.lastIndex(where: { ids.contains($0.id) }),
              let place = shown.lastIndex(where: { $0.id == native[last].id }) else { return 0 }
        return SwitchDeliveryCheck.requestCount(Array(native[...last]))
            + SwitchDeliveryCheck.requestCount(Array(shown[(place + 1)...]))
    }

    private static func afterLastShownRequest(native: [TranscriptEntry], shown: [TranscriptEntry]) -> [TranscriptEntry] {
        guard let last = shown.last(where: { if case .user = $0.content { true } else { false } }),
              case let .user(text, _) = last.content else { return native }
        let wanted = SwitchDeliveryCheck.fingerprint(YardletContextEnvelope.personText(text))
        guard let match = native.lastIndex(where: { entry in
            guard case let .user(text, _) = entry.content else { return false }
            return SwitchDeliveryCheck.fingerprint(YardletContextEnvelope.personText(text)) == wanted
        }) else { return [] }
        let rest = native[native.index(after: match)...]
        guard let next = rest.firstIndex(where: { if case .user = $0.content { true } else { false } }) else { return [] }
        return Array(native[next...])
    }
}
