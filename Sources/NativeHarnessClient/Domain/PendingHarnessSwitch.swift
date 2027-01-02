import Foundation

struct HarnessSwitchTarget: Equatable, Sendable {
    var harness: HarnessKind
    var connection: ProviderConnection?
    var scope: SessionEnvironmentScope = .native
    var runtimeExecutableURL: URL
}

struct PendingSwitchSend: Codable, Hashable, Sendable {
    let targetHarness: HarnessKind
    var targetProviderSessionID: String?
    let targetStorageLocation: TaskStorageLocation
    let clientMessageUUID: String
    let promptFingerprint: String
    let startedAt: Date
    var receivedFirstReply: Bool
    let messageText: String
    var transcriptEntryID: UUID? = nil
    var message: CodexComposerDraft?
    var returnsToQueue: Bool?

    var written: CodexComposerDraft { message ?? CodexComposerDraft(messageText) }

    func hash(into hasher: inout Hasher) { hasher.combine(clientMessageUUID) }
}

struct PendingHarnessSwitch: Codable, Hashable, Sendable {
    enum Phase: String, Codable, Sendable {
        case prepared
        case sent
        case deliveredWithoutReply
        case uncertain
    }

    let originEntryID: UUID
    let targetEntryID: UUID
    let isReturn: Bool
    var phase: Phase
    let boundary: TaskArchiveBoundary
    var context: String
    let preparedAt: Date
    var send: PendingSwitchSend?
    var originContext: SideChatContext?
    var carry: HarnessSwitchCarry?

    var blocksResend: Bool { phase == .deliveredWithoutReply || phase == .uncertain }

    func isSameSend(as other: PendingHarnessSwitch) -> Bool {
        targetEntryID == other.targetEntryID && preparedAt == other.preparedAt && phase == other.phase
            && send?.clientMessageUUID == other.send?.clientMessageUUID
    }
}

enum HarnessSwitchError: Error, Equatable, LocalizedError {
    case busy
    case sameHarness
    case alreadySwitching
    case deliveryUnknown
    case alreadyDelivered
    case modeNotSaved
    case planned
    case needsFullAccess
    case deviceRemoved

    var errorDescription: String? {
        switch self {
        case .busy, .planned: L10n.string("Wait for the current turn to end before choosing another AI.")
        case .sameHarness: L10n.string("This task already uses that AI.")
        case .alreadySwitching, .deliveryUnknown:
            L10n.string("Yardlet is still checking whether the last message reached the other AI.")
        case .alreadyDelivered: L10n.string("This message already reached the other AI.")
        case .modeNotSaved: L10n.string("Yardlet couldn't save what goes with this message, so it wasn't sent. Choose again, then send.")
        case .needsFullAccess: L10n.string("The device that asked for this switch can't choose an AI that acts without asking.")
        case .deviceRemoved: L10n.string("The device that asked for this switch can no longer use this computer.")
        }
    }
}

extension TaskSessionChain {
    mutating func prepareSwitch(
        to target: HarnessSwitchTarget, workspaceURL: URL, options: [String: String]?, boundary: TaskArchiveBoundary,
        context: String, device: String, originContext: SideChatContext?, at date: Date
    ) throws -> TaskSessionEntry {
        guard pending == nil || pending?.phase == .prepared else { throw HarnessSwitchError.alreadySwitching }
        if pending != nil { cancelPrepared(at: date) }
        guard let origin = activeEntry else { throw HarnessSwitchError.busy }
        guard origin.harness != target.harness else { throw HarnessSwitchError.sameHarness }
        let storage = TaskStorageLocation(scope: target.scope, connection: target.connection,
                                          runtimeExecutableURL: target.runtimeExecutableURL, workspaceURL: workspaceURL)
        let range = TaskHandoffRange(start: boundary, end: nil, startedAt: date, endedAt: nil)
        let targetID: UUID
        let isReturn: Bool
        if let returning = returnEntry(for: target, device: device),
           let index = entries.firstIndex(where: { $0.id == returning.id }) {
            entries[index].ranges.append(range)
            entries[index].storage.runtimeExecutablePath = storage.runtimeExecutablePath
            entries[index].storage.workspacePath = storage.workspacePath
            if let options { entries[index].providerOptions = options }
            targetID = entries[index].id
            isReturn = true
        } else {
            let entry = TaskSessionEntry(
                id: UUID(), harness: target.harness, device: device, providerSessionID: nil, storage: storage,
                order: (entries.map(\.order).max() ?? -1) + 1, providerOptions: options ?? [:], ranges: [range],
                createdAt: date, lastUsedAt: date)
            entries.append(entry)
            targetID = entry.id
            isReturn = false
        }
        if let index = entries.firstIndex(where: { $0.id == origin.id }), let last = entries[index].ranges.indices.last {
            entries[index].ranges[last].end = boundary
            entries[index].ranges[last].endedAt = date
        }
        pending = PendingHarnessSwitch(originEntryID: origin.id, targetEntryID: targetID, isReturn: isReturn,
                                       phase: .prepared, boundary: boundary, context: context, preparedAt: date,
                                       send: nil, originContext: originContext)
        guard let prepared = entries.first(where: { $0.id == targetID }) else { throw HarnessSwitchError.busy }
        return prepared
    }

    func returnEntry(for target: HarnessSwitchTarget, device: String) -> TaskSessionEntry? {
        entries.last {
            $0.harness == target.harness && $0.device == device && $0.providerSessionID != nil && $0.sessionGone != true
                && $0.storage.connection?.id == target.connection?.id && $0.storage.scope == target.scope
        }
    }

    mutating func markSessionGone(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].sessionGone = true
    }

    @discardableResult
    mutating func cancelPrepared(at date: Date) -> TaskSessionEntry? {
        guard let pending else { return activeEntry }
        if let index = entries.firstIndex(where: { $0.id == pending.targetEntryID }) {
            if pending.isReturn {
                if entries[index].ranges.count > 1 { entries[index].ranges.removeLast() }
            } else {
                entries.remove(at: index)
            }
        }
        if let index = entries.firstIndex(where: { $0.id == pending.originEntryID }), let last = entries[index].ranges.indices.last {
            entries[index].ranges[last].end = nil
            entries[index].ranges[last].endedAt = nil
        }
        activeEntryID = pending.originEntryID
        self.pending = nil
        return activeEntry
    }

    mutating func markSent(_ send: PendingSwitchSend) {
        pending?.phase = .sent
        pending?.send = send
    }

    mutating func takeBackSend(_ clientMessageUUID: String) {
        guard pending?.phase == .sent, pending?.send?.clientMessageUUID == clientMessageUUID else { return }
        pending?.phase = .prepared
        pending?.send = nil
    }

    mutating func noteTargetSession(_ providerSessionID: String?) {
        guard let pending, let providerSessionID,
              let index = entries.firstIndex(where: { $0.id == pending.targetEntryID }) else { return }
        entries[index].providerSessionID = providerSessionID
        self.pending?.send?.targetProviderSessionID = providerSessionID
    }

    mutating func confirm(at date: Date) {
        guard let pending else { return }
        activeEntryID = pending.targetEntryID
        if let index = entries.firstIndex(where: { $0.id == pending.targetEntryID }) { entries[index].lastUsedAt = date }
        self.pending = nil
    }

    mutating func settle(_ verdict: SwitchDeliveryVerdict, at date: Date) -> TaskSessionEntry? {
        switch verdict {
        case .replied:
            confirm(at: date)
        case .deliveredWithoutReply:
            guard let pending else { return activeEntry }
            activeEntryID = pending.targetEntryID
            self.pending?.phase = .deliveredWithoutReply
        case .uncertain:
            pending?.phase = .uncertain
            return nil
        case .notDelivered:
            return cancelPrepared(at: date)
        }
        return activeEntry
    }

    func harness(atTurnStartedAt date: Date) -> HarnessKind? {
        entry(atTurnStartedAt: date)?.harness
    }

    func entry(atTurnStartedAt date: Date) -> TaskSessionEntry? {
        entries.last { entry in entry.ranges.contains { $0.contains(date) } }
    }
}
