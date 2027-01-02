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
        let startsSwitch = request.taskID.map(holdsHarnessSwitch) == true
        let answer = await answer(to: request, press: press, isRepeatSafe: startsSwitch ? false : nil, isUnchanged: isUnchanged)
        if !answer.ok { refuse(answer.error, of: request.taskID) }
        return answer.ok
    }

    func sendPart(_ part: RemoteUploadPart, of sending: RemoteFileSending) async -> RemoteResponse {
        guard sending.isUnchanged else { return .failure("", RemoteError(.unavailable)) }
        let answer = await answer(to: .uploadFile(part), press: sending.press, isRepeatSafe: true) { sending.goesOnAfterLoss }
        if answer.ok { sending.arrived() }
        return answer
    }

    func answer(to request: RemoteRequest, press: RemoteMessagePress, isRepeatSafe: Bool? = nil,
                isUnchanged: @MainActor () -> Bool) async -> RemoteResponse {
        while true {
            let quiet = askingLineWhenQuiet()
            let answer = await response(to: request)
            quiet.cancel()
            guard answer.error == Self.notConnected,
                  await isBack(for: press, isRepeatSafe: isRepeatSafe, isUnchanged: isUnchanged),
                  await goesToSameHarness(request), isUnchanged() else { return answer }
        }
    }

    var mayHaveStarted: String {
        L10n.format("The connection to %@ was lost before it answered, so the task may have started. Look for it in the task list before you start it again.", name)
    }

    func requestOnceBack(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        guard comesBackSoon || heldRequestCount > 0 else { return self.request(request, onResponse: onResponse) }
        let previous = heldRequests
        heldRequestCount += 1
        heldRequests = Task { [weak self] in
            await previous?.value
            while self?.comesBackSoon == true { try? await Task.sleep(for: .milliseconds(100)) }
            await self?.delivery(of: request, onResponse: onResponse).value
            self?.heldRequestCount -= 1
        }
    }

    func askingLineWhenQuiet() -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: RemoteMessagePress.quietLine)
            if !Task.isCancelled { self?.askLine() }
        }
    }

    private func isBack(for press: RemoteMessagePress, isRepeatSafe: Bool?, isUnchanged: @MainActor () -> Bool) async -> Bool {
        while true {
            let comesBack = connection != .removed && connection != .stopped && (isConnected || host.connectsAutomatically)
            switch press.next(at: .now, hostKnowsIDs: isRepeatSafe ?? offersMessageIDs, isUnchanged: isUnchanged(),
                              isBack: isConnected && isListCurrent, comesBack: comesBack) {
            case .sendAgain: return true
            case .giveUp: return false
            case .wait: try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
