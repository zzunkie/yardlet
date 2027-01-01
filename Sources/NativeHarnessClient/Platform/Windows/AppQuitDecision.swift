import Foundation

enum AppUpdateDecision: Equatable, Sendable {
    case keepOpen
    case waitForTasks(confirmedVersion: String?)
    case leave(confirmedVersion: String?)

    static func of(_ offer: AppUpdateOffer, answer: YardletUpdateOffer?) -> Self {
        switch answer {
        case .waitForTasks: .waitForTasks(confirmedVersion: offer.confirmedVersion)
        case .installNow: .leave(confirmedVersion: offer.confirmedVersion)
        case .cancel: .keepOpen
        case nil: offer.requiresConfirmation ? .keepOpen : .leave(confirmedVersion: nil)
        }
    }
}

struct AppQuitPlan: Equatable, Sendable {
    let restart: AppUpdateRestart
    let confirmedVersion: String?
    let reopens: Bool

    init(reopens: Bool, restart: AppUpdateRestart, confirmedVersion: String?, hasUpdater: Bool) {
        self.restart = reopens && restart == .none ? .whileWatched : restart
        self.confirmedVersion = confirmedVersion
        self.reopens = reopens && !hasUpdater
    }
}
