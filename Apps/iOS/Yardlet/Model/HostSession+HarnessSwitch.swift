import Foundation
import YardletMobileCore
import YardletRemote

extension HostSession {
    var showsHarnessSwitch: Bool { isConnected && harnessSwitch }

    func switchState(_ taskID: String) -> RemoteHarnessSwitchState? {
        showsHarnessSwitch ? composerStates[taskID]?.harnessSwitch : nil
    }

    func holdsHarnessSwitch(_ taskID: String) -> Bool {
        harnessSwitch && composerStates[taskID]?.harnessSwitch?.waits == true
    }

    func offersAnotherHarness(_ taskID: String) -> Bool {
        switchState(taskID)?.offersAnotherHarness == true
    }

    func chooseHarness(_ taskID: String, _ harness: String) async -> String? {
        let reply = await switchHarness(taskID, .choose(harness: harness))
        await readTaskSettings(taskID)
        return reply.ok ? nil : commandError
    }

    func undoHarnessSwitch(_ taskID: String, switchID: String) async -> String? {
        let reply = await switchHarness(taskID, .resolve(.undo, switchID: switchID))
        return reply.ok ? reply.returnedMessage : nil
    }
}

enum HarnessSwitchWords {
    static func pickerNote(_ state: RemoteHarnessSwitchState) -> String? {
        let target = state.targetName
        switch state.phase {
        case .planned where state.failed == true:
            return String(localized: "\(target) can't take over yet. Choose again or cancel.")
        case .planned:
            return String(localized: "\(target) takes over when the current work ends.")
        case .prepared where state.mode == .none:
            return String(localized: "From the next message, \(target) takes over, without the conversation so far.")
        case .prepared:
            return state.isReturn == true
                ? String(localized: "From the next message, \(target) picks up again. Only what happened since goes with it.")
                : String(localized: "From the next message, \(target) takes over. The key record so far goes with it.")
        default:
            return nil
        }
    }

    static func barTitle(_ state: RemoteHarnessSwitchState) -> String {
        switch state.bar {
        case .staysBehind: String(localized: "The conversation so far stays behind")
        case .onlySince: String(localized: "Only what happened since goes with it")
        case .goesAlong: String(localized: "The conversation so far goes with this message")
        }
    }

    static func summary(_ state: RemoteHarnessSwitchState) -> String? {
        guard let summary = state.summary else { return nil }
        var parts = [String(localized: "\(summary.userMessages) messages from you") + ", "
            + String(localized: "\(summary.changedFiles) changed files")]
        if summary.omittedUserMessages > 0 { parts.append(note(.olderMessagesLeftOut(summary.omittedUserMessages))) }
        return parts.joined(separator: " · ")
    }

    static func note(_ note: MobileHarnessSwitchNote) -> String {
        switch note {
        case .nothingGoes: String(localized: "No record goes this time. The new AI receives only this message.")
        case .terminalTurnsLeftOut: String(localized: "Conversations held separately in the terminal aren't included.")
        case let .olderMessagesLeftOut(count): String(localized: "\(count) older messages were left out.")
        case .imagesAsPaths: String(localized: "This AI doesn't take images, so only their locations go.")
        case let .imagesAttached(count): String(localized: "\(count) images from your last message are attached again.")
        }
    }

    static func mode(_ mode: RemoteHarnessSwitchMode) -> String {
        switch mode {
        case .full: String(localized: "Key record")
        case .short: String(localized: "Shorter")
        case .none: String(localized: "Don't send")
        }
    }

    static func block(_ block: MobileHarnessSwitchBlock) -> String {
        switch block {
        case .signIn: String(localized: "Sign in needed")
        case .limit: String(localized: "Limit reached")
        case .terminal: String(localized: "Full access needed")
        case .other: String(localized: "Unavailable")
        }
    }

    static func markTitle(_ mark: RemoteHarnessSwitchMark) -> String {
        mark.isReturn == true ? String(localized: "\(mark.harnessName) again from here")
            : String(localized: "\(mark.harnessName) from here")
    }

    static func markLink(_ mark: RemoteHarnessSwitchMark) -> String {
        mark.isReturn == true ? String(localized: "Only what happened since") : String(localized: "View handoff")
    }

    static func heading(_ heading: MobileHandoffRecord.Heading) -> String {
        switch heading {
        case .firstRequest: String(localized: "First request")
        case .yourMessages: String(localized: "Your messages")
        case .recentConversation: String(localized: "Recent conversation")
        case .changedFiles: String(localized: "Changed files")
        case .noteToAI: String(localized: "Note to the AI")
        }
    }

    static func speaker(_ speaker: MobileHandoffRecord.Speaker) -> String {
        switch speaker {
        case .you: String(localized: "You")
        case .ai: String(localized: "AI")
        case .plan: String(localized: "Plan")
        case let .from(name): String(localized: "From \(name)")
        case .anotherTask: String(localized: "Another task")
        case .scheduledTask: String(localized: "Scheduled task")
        }
    }

    static func recordNote(_ note: MobileHandoffRecord.Note) -> String {
        switch note {
        case .nothing: String(localized: "None")
        case .firstRequestLeftOut: String(localized: "The first request was left out.")
        case .replyBeginningLeftOut: String(localized: "The beginning of this reply was left out.")
        case let .olderMessagesLeftOut(count): Self.note(.olderMessagesLeftOut(count))
        case let .olderRepliesLeftOut(count): String(localized: "\(count) older AI replies were left out.")
        case let .olderFilesLeftOut(count): String(localized: "\(count) older changed files were left out.")
        }
    }
}
