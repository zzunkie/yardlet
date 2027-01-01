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

    static func addedTurns(native: [TranscriptEntry], shown: [TranscriptEntry]) -> [TranscriptEntry] {
        let known = SwitchDeliveryCheck.requestCount(shown)
        var requests = 0
        guard let start = native.firstIndex(where: { entry in
            guard case .user = entry.content else { return false }
            requests += 1
            return requests > known
        }) else { return [] }
        return Array(native[start...])
    }
}
