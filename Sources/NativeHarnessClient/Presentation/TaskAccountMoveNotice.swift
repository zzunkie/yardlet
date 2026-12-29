import Foundation
import YardletRemote

struct TaskAccountMoveNotice {
    let accountName: String
    var waitsFor: AccountMoveBlocker? = .turn
    let cancel: @MainActor () -> Void

    var isUnderway: Bool { waitsFor == nil }

    var text: String {
        let name = accountName
        return switch waitsFor {
        case nil: L10n.format("Moving to %@…", name)
        case .turn: L10n.format("Moving to %@ after this turn", name)
        case .request: L10n.format("Moving to %@ once its request is answered", name)
        case .messages: L10n.format("Moving to %@ once the message on its way is delivered", name)
        case .shellCommand: L10n.format("Moving to %@ when its shell command ends", name)
        case .backgroundWork: L10n.format("Moving to %@ when its background work ends", name)
        case .agents: L10n.format("Moving to %@ when the agents it runs finish", name)
        case .edit: L10n.format("Moving to %@ once you finish editing the message", name)
        case .otherChange: L10n.format("Moving to %@ when the change under way ends", name)
        }
    }
}

extension AppModel {
    func accountMoveNotice(for session: SessionRecord) -> TaskAccountMoveNotice? {
        accountSwitchesAfterTurn[session.id].map { connection in
            TaskAccountMoveNotice(
                accountName: accountChoice(harness: session.harness, connection: TaskAccountSwitch.binding(for: connection)).title,
                waitsFor: AppModel.isWorking(session) ? .turn : accountMoveHolds[session.id]?.waitsFor ?? .backgroundWork,
                cancel: { [weak self] in self?.cancelAccountSwitchAfterTurn(for: session.id) })
        }
    }
}

extension AppModel {
    func shownAccountMove(for session: SessionRecord) -> TaskAccountMoveNotice? {
        accountMoveNotice(for: session) ?? accountMoveUnderway(for: session)
    }

    func accountMoveUnderway(for session: SessionRecord) -> TaskAccountMoveNotice? {
        switchingAccounts.target(of: session.id).map { target in
            TaskAccountMoveNotice(
                accountName: accountChoice(harness: session.harness, connection: TaskAccountSwitch.binding(for: target)).title,
                waitsFor: nil, cancel: {})
        }
    }
}

extension RemoteTaskNotices {
    @MainActor
    var providerNotices: TaskProviderNotices {
        var result = TaskProviderNotices(resumedAfterRestart: resumedAfterRestart == true, reconnecting: reconnecting == true)
        if let warning {
            result.limitWarning = HarnessRateLimit(
                status: .warning, window: warning.window.flatMap(HarnessRateLimit.Window.init(rawValue:)), model: warning.model,
                resetsAt: warningReset.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                usedFraction: warning.usedFraction, isUsingOverage: warning.overage == true)
        }
        return result
    }

    func accountMoveNotice(cancel: @escaping @MainActor () -> Void) -> TaskAccountMoveNotice? {
        accountName.map {
            TaskAccountMoveNotice(accountName: $0, waitsFor: accountMoveInTurn != false ? .turn : .backgroundWork,
                                  cancel: cancel)
        }
    }
}
