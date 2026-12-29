import Foundation

extension HarnessSignIn.Phase {
    func spoken(for harness: HarnessKind) -> String? {
        let name = harness.displayName
        switch self {
        case .signedIn:
            return L10n.format("Signed in to %@.", name)
        case let .notSignedIn(reason, _):
            return reason == Self.notCompleted ? reason : L10n.format("%@ is still not signed in.", name)
        case let .inside(progress) where progress.code != nil && progress.phase != .cancelled:
            return progress.title + " · " + L10n.string("Verification code")
        default:
            return note(for: harness)
        }
    }
}

struct SignInVoice {
    static let stay: Duration = .seconds(120)

    private var told: [String: Set<String>] = [:]
    private var waiting: [String: (words: String, since: ContinuousClock.Instant)] = [:]

    mutating func follow(_ id: String, _ phase: HarnessSignIn.Phase?, after old: HarnessSignIn.Phase?, of harness: HarnessKind,
                         at time: ContinuousClock.Instant = .now) {
        if phase?.isRunning == true, old?.isRunning != true { told[id] = nil }
        guard let words = phase?.spoken(for: harness), told[id]?.contains(words) != true else {
            waiting[id] = nil
            return
        }
        if waiting[id]?.words != words { waiting[id] = (words, time) }
    }

    func waits(_ id: String, at time: ContinuousClock.Instant = .now) -> Bool {
        waiting[id].map { time - $0.since < Self.stay } == true
    }

    mutating func take(_ id: String, at time: ContinuousClock.Instant = .now) -> String? {
        guard waits(id, at: time), let words = waiting.removeValue(forKey: id)?.words else { return nil }
        told[id, default: []].insert(words)
        return words
    }
}
