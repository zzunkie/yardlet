import Foundation
import YardletRemote

public enum MobileHarnessSwitchStage: Equatable, Sendable {
    case none
    case planned
    case prepared
    case sending
    case uncertain
    case deliveredWithoutReply

    public init(_ name: String) {
        switch name {
        case RemoteHarnessSwitchStage.planned: self = .planned
        case RemoteHarnessSwitchStage.prepared: self = .prepared
        case RemoteHarnessSwitchStage.sending: self = .sending
        case RemoteHarnessSwitchStage.uncertain: self = .uncertain
        case RemoteHarnessSwitchStage.deliveredWithoutReply: self = .deliveredWithoutReply
        default: self = .none
        }
    }
}

public enum MobileHarnessSwitchBlock: Equatable, Sendable {
    case signIn
    case limit
    case terminal
    case other
}

public enum MobileHarnessSwitchBar: Equatable, Sendable {
    case staysBehind
    case onlySince
    case goesAlong
}

public enum MobileHarnessSwitchNote: Equatable, Sendable {
    case terminalTurnsLeftOut
    case olderMessagesLeftOut(Int)
    case imagesAsPaths
    case imagesAttached(Int)
}

public extension RemoteHarnessSwitchState {
    var phase: MobileHarnessSwitchStage { MobileHarnessSwitchStage(stage) }

    var waits: Bool { phase != .none }

    var blocksSending: Bool { phase == .sending || phase == .uncertain }

    var takesChoices: Bool { phase == .none || phase == .planned || phase == .prepared }

    var mode: RemoteHarnessSwitchMode { carry.flatMap { RemoteHarnessSwitchMode(rawValue: $0.mode) } ?? .full }

    var shownChoices: [RemoteHarnessSwitchChoice] {
        choices.filter { $0.blocker != RemoteHarnessSwitchBlocker.notInstalled }
    }

    var offersAnotherHarness: Bool {
        takesChoices && shownChoices.contains { $0.isChoosable }
    }

    var bar: MobileHarnessSwitchBar {
        if mode == .none { return .staysBehind }
        return isReturn == true ? .onlySince : .goesAlong
    }

    var summary: (userMessages: Int, changedFiles: Int, omittedUserMessages: Int)? {
        guard mode != .none, let carry else { return nil }
        return (carry.userMessages, carry.changedFiles ?? 0, carry.omittedUserMessages ?? 0)
    }

    var notes: [MobileHarnessSwitchNote] {
        guard let carry else { return [] }
        if mode == .none { return [] }
        var notes: [MobileHarnessSwitchNote] = []
        if carry.omitsTerminalTurns == true { notes.append(.terminalTurnsLeftOut) }
        if let omitted = carry.omittedUserMessages, omitted > 0 { notes.append(.olderMessagesLeftOut(omitted)) }
        if carry.imagesAsPaths == true {
            notes.append(.imagesAsPaths)
        } else if let images = carry.attachedImages, images > 0 {
            notes.append(.imagesAttached(images))
        }
        return notes
    }

    func canChoose(_ choice: RemoteHarnessSwitchChoice) -> Bool {
        guard takesChoices, choice.blocker == nil else { return false }
        if phase == .planned { return choice.harness != targetHarness || failed == true }
        return choice.current != true
    }

    func isSelected(_ choice: RemoteHarnessSwitchChoice) -> Bool {
        phase == .planned ? choice.harness == targetHarness : choice.current == true
    }

    func previewMatches(_ preview: RemoteHarnessSwitchPreview) -> Bool {
        preview.id == id && preview.mode == carry?.mode
    }
}

public extension RemoteHarnessSwitchChoice {
    var block: MobileHarnessSwitchBlock? {
        switch blocker {
        case nil: nil
        case RemoteHarnessSwitchBlocker.signIn?: .signIn
        case RemoteHarnessSwitchBlocker.limit?: .limit
        case RemoteHarnessSwitchBlocker.terminal?: .terminal
        default: .other
        }
    }

    var isChoosable: Bool { blocker == nil && current != true }

    var lowestLimit: Limit? { limits?.min { $0.remainingPercent < $1.remainingPercent } }
}

public struct MobileTaskRereads: Equatable, Sendable {
    public var settings: Bool
    public var composer: Bool

    public init(settings: Bool, composer: Bool) {
        self.settings = settings
        self.composer = composer
    }
}

public enum MobileHarnessSwitchRules {
    public static func rereads(taskControls: (was: Bool, now: Bool), composer: (was: Bool, now: Bool),
                               hostSwitches: Bool, hasSwitchState: Bool) -> MobileTaskRereads {
        MobileTaskRereads(settings: !taskControls.was && taskControls.now,
                          composer: composer.now && (!composer.was || hostSwitches && !hasSwitchState))
    }

    public static func asksBeforeRepeating(_ message: MobileQueuedMessage, hostSwitches: Bool) -> Bool {
        hostSwitches && message.tried
    }

    public static func mayRepeat(after read: RemoteComposerState?) -> Bool {
        read.map { $0.harnessSwitch?.waits != true } ?? false
    }

    public static func queuesWords(queues: Bool, wordsOnly: Bool, state: RemoteHarnessSwitchState?) -> Bool {
        queues && wordsOnly && state?.waits != true
    }

    public static func returnedDraft(_ returned: String?, into draft: String) -> String? {
        guard let returned, !returned.isEmpty else { return nil }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? returned : "\(returned)\n\n\(draft)"
    }

    public static func latestUsageLimitItemID(in turns: [[RemoteItem]]) -> String? {
        for turn in turns.reversed() {
            if turn.contains(where: { $0.kind == .turn && $0.status == "running" }) { return nil }
            if turn.allSatisfy(isTrailingLimitIgnored) { continue }
            guard let limitIndex = turn.lastIndex(where: {
                $0.kind == .error && $0.errorKind == "usageLimit" && $0.inWork != true
            }) else { return nil }
            let after = turn.index(after: limitIndex)
            guard turn[after...].allSatisfy({ isTrailingLimitIgnored($0) || $0.inWork == true }) else { return nil }
            return turn[limitIndex].id
        }
        return nil
    }

    private static func isTrailingLimitIgnored(_ item: RemoteItem) -> Bool {
        if item.queued == true { return true }
        switch item.kind {
        case .user: return item.sender?.kind == "backgroundTask"
        case .turn: return item.status != "running" && item.switchMark == nil
        default: return false
        }
    }
}
