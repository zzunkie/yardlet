import Foundation
import YardletRemote

enum RemoteHarnessSwitchWire {
    static func name(of stage: HarnessHandoffState.Stage) -> String {
        switch stage {
        case .none: RemoteHarnessSwitchStage.none
        case .planned: RemoteHarnessSwitchStage.planned
        case .prepared: RemoteHarnessSwitchStage.prepared
        case .sending: RemoteHarnessSwitchStage.sending
        case .uncertain: RemoteHarnessSwitchStage.uncertain
        case .deliveredWithoutReply: RemoteHarnessSwitchStage.deliveredWithoutReply
        }
    }

    static func stage(named name: String) -> HarnessHandoffState.Stage {
        switch name {
        case RemoteHarnessSwitchStage.planned: .planned
        case RemoteHarnessSwitchStage.prepared: .prepared
        case RemoteHarnessSwitchStage.sending: .sending
        case RemoteHarnessSwitchStage.uncertain: .uncertain
        case RemoteHarnessSwitchStage.deliveredWithoutReply: .deliveredWithoutReply
        default: .none
        }
    }
}

extension RemoteHarnessSwitchCarry {
    init(_ carry: HarnessHandoffCarry) {
        func some(_ count: Int) -> Int? { count == 0 ? nil : count }
        self.init(mode: carry.mode.rawValue, userMessages: carry.userMessages,
                  omittedUserMessages: some(carry.omittedUserMessages), agentReplies: some(carry.agentReplies),
                  omittedAgentReplies: some(carry.omittedAgentReplies), changedFiles: some(carry.changedFiles),
                  attachedImages: some(carry.attachedImages), imagesAsPaths: carry.sendsImagesAsPaths ? true : nil,
                  omitsTerminalTurns: carry.includesTerminalTurns ? nil : true)
    }
}

extension HarnessHandoffCarry {
    init(_ carry: RemoteHarnessSwitchCarry) {
        self.init(mode: HarnessSwitchContextMode(rawValue: carry.mode) ?? .full, userMessages: carry.userMessages,
                  omittedUserMessages: carry.omittedUserMessages ?? 0, agentReplies: carry.agentReplies ?? 0,
                  omittedAgentReplies: carry.omittedAgentReplies ?? 0, changedFiles: carry.changedFiles ?? 0,
                  attachedImages: carry.attachedImages ?? 0, sendsImagesAsPaths: carry.imagesAsPaths == true,
                  includesTerminalTurns: carry.omitsTerminalTurns != true)
    }
}

extension HarnessHandoffState {
    init(_ state: RemoteHarnessSwitchState) {
        self.init(stage: RemoteHarnessSwitchWire.stage(named: state.stage), origin: HarnessKind(rawValue: state.originHarness),
                  target: HarnessKind(rawValue: state.targetHarness), isReturn: state.isReturn == true,
                  carry: state.carry.map(HarnessHandoffCarry.init))
    }
}

extension RemoteHarnessSwitchState {
    func choice(of harness: HarnessKind) -> RemoteHarnessSwitchChoice? {
        choices.first { $0.harness == harness.rawValue }
    }
}

extension RemoteHarnessSwitchChoice {
    init(_ choice: HarnessSwitchChoice, leaving current: HarnessKind, installed: Set<HarnessKind>,
         runsWithoutAsking: () -> Bool) {
        let isCurrent = choice.harness == current
        let isMissing = !isCurrent && !choice.isNow && !installed.contains(choice.harness)
        let needsTerminal = !isCurrent && !isMissing && runsWithoutAsking()
        let blocker: String? = if isMissing { RemoteHarnessSwitchBlocker.notInstalled } else {
            switch choice.blocker {
            case .signIn?: RemoteHarnessSwitchBlocker.signIn
            case .limit?: RemoteHarnessSwitchBlocker.limit
            case .notOnHost?: RemoteHarnessSwitchBlocker.notInstalled
            case .fullAccess?: RemoteHarnessSwitchBlocker.terminal
            case nil: nil
            }
        }
        self.init(harness: choice.harness.rawValue, harnessName: choice.harness.displayName, current: isCurrent ? true : nil,
                  working: choice.isNow ? true : nil,
                  limits: choice.limits.isEmpty ? nil : choice.limits.map {
                      Limit(name: $0.name, remainingPercent: ($0.remaining.fraction * 10_000).rounded() / 100)
                  }, blocker: blocker, needsTerminal: needsTerminal ? true : nil)
    }
}

extension HarnessSwitchChoice {
    init(_ choice: RemoteHarnessSwitchChoice, host: String) {
        self.init(harness: HarnessKind(rawValue: choice.harness),
                  limits: (choice.limits ?? []).map { .init(name: $0.name, remaining: .init(remainingPercent: $0.remainingPercent)) },
                  isNow: choice.working == true)
        blocker = switch choice.blocker {
        case RemoteHarnessSwitchBlocker.signIn?: .signIn
        case RemoteHarnessSwitchBlocker.limit?: .limit
        case RemoteHarnessSwitchBlocker.terminal?: .fullAccess
        case nil: nil
        default: .notOnHost(host)
        }
    }

    static func remote(_ choices: [RemoteHarnessSwitchChoice], host: String, here: Set<HarnessKind>) -> [HarnessSwitchChoice] {
        choices.compactMap { choice in
            let kind = HarnessKind(rawValue: choice.harness)
            guard HarnessCatalog.descriptor(for: kind) != nil,
                  choice.blocker != RemoteHarnessSwitchBlocker.notInstalled || here.contains(kind) else { return nil }
            return HarnessSwitchChoice(choice, host: host)
        }
    }
}

extension RemoteHarnessSwitchMark {
    init(_ mark: HarnessSwitchMark) {
        self.init(id: mark.id, harness: mark.harness.rawValue, harnessName: mark.harness.displayName,
                  isReturn: mark.isReturn ? true : nil, hasHandoff: mark.handoff?.isEmpty == false ? true : nil)
    }
}

extension HarnessSwitchMark {
    init(_ mark: RemoteHarnessSwitchMark) {
        self.init(id: mark.id, harness: HarnessKind(rawValue: mark.harness), isReturn: mark.isReturn == true,
                  startedAt: .distantPast, handoff: nil, isReadOnDemand: true, hasHandoff: mark.hasHandoff == true)
    }
}
