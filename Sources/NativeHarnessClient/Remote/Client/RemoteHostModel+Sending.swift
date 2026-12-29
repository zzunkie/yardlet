import Foundation
import YardletRemote

struct RemoteMessagePress {
    enum Step: Equatable {
        case sendAgain
        case wait
        case giveUp
    }

    static let limit: Duration = .seconds(60)
    static let quietLine: Duration = .seconds(5)
    let at: ContinuousClock.Instant

    func next(at now: ContinuousClock.Instant, hostKnowsIDs: Bool, isUnchanged: Bool, isBack: Bool, comesBack: Bool) -> Step {
        guard hostKnowsIDs, isUnchanged, comesBack, now - at < Self.limit else { return .giveUp }
        return isBack ? .sendAgain : .wait
    }
}

extension RemoteHostModel {
    func sendMessage(_ request: RemoteRequest, press: RemoteMessagePress = RemoteMessagePress(at: .now),
                     isUnchanged: @MainActor () -> Bool) async -> Bool {
        while true {
            let quiet = askingLineWhenQuiet()
            let answer = await response(to: request)
            quiet.cancel()
            if answer.ok { return true }
            guard answer.error == Self.notConnected, await isBack(for: press, isUnchanged: isUnchanged) else {
                commandError = Self.message(for: answer.error, host: name)
                return false
            }
        }
    }

    func askingLineWhenQuiet() -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: RemoteMessagePress.quietLine)
            if !Task.isCancelled { self?.askLine() }
        }
    }

    private func isBack(for press: RemoteMessagePress, isUnchanged: @MainActor () -> Bool) async -> Bool {
        while true {
            let comesBack = connection != .removed && connection != .stopped && (isConnected || host.connectsAutomatically)
            switch press.next(at: .now, hostKnowsIDs: offersMessageIDs, isUnchanged: isUnchanged(),
                              isBack: isConnected && isListCurrent, comesBack: comesBack) {
            case .sendAgain: return true
            case .giveUp: return false
            case .wait: try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
