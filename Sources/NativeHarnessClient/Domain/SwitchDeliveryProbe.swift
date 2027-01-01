import Foundation

struct SwitchDeliveryProbe: Sendable {
    var claude: ClaudeSubagentTranscriptReader?
    var codex: (any CodexThreadReading)?
    var antigravity: AntigravityConversationStore

    func verdict(of send: PendingSwitchSend, sessionID: String) async -> SwitchDeliveryVerdict {
        switch send.targetHarness {
        case .claudeCode:
            guard let reader = claude else { return .uncertain }
            let uuid = send.clientMessageUUID
            do {
                let (request, reply) = try await Task.detached(priority: .userInitiated) {
                    (try reader.request(savedUnder: uuid, sessionID: sessionID),
                     try reader.hasReply(to: uuid, sessionID: sessionID))
                }.value
                return SwitchDeliveryCheck.claude(savedRequest: request, hasReply: reply)
            } catch {
                return .uncertain
            }
        case .codex:
            guard let reader = codex else { return .uncertain }
            do {
                let state = try await reader.readThreadPresentation(threadID: sessionID, newestTurns: 5)
                return SwitchDeliveryCheck.codex(state, since: send.startedAt, fingerprint: send.promptFingerprint)
            } catch let failure as CodexRPCRequestFailure where failure.isUnsavedThread {
                return .notDelivered
            } catch {
                return .uncertain
            }
        case .antigravityCLI:
            let conversations = antigravity
            do {
                let read = try await Task.detached(priority: .userInitiated) {
                    try conversations.readTranscript(conversationID: sessionID)
                }.value
                return SwitchDeliveryCheck.transcript(read.entries, since: send.startedAt,
                                                      fingerprint: send.promptFingerprint)
            } catch AntigravityConversationStoreError.missingTranscript {
                return .notDelivered
            } catch {
                return .uncertain
            }
        default:
            return .uncertain
        }
    }
}
