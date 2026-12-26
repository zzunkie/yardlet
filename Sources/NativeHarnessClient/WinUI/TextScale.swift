import Foundation
import UWP

@MainActor
final class Followers {
    private struct Follower {
        weak var owner: AnyObject?
        let changed: @MainActor () -> Void
    }

    private var followers: [Follower] = []

    func add(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        followers.removeAll { $0.owner == nil }
        followers.append(Follower(owner: owner, changed: changed))
    }

    func tell() {
        let told = followers
        for follower in told where follower.owner != nil { follower.changed() }
    }
}

@MainActor
final class TextScale {
    static let shared = TextScale()

    private static let settling: Swift.Duration = .milliseconds(500)
    private(set) var value: WindowsTextScale
    private let settings = UWP.UISettings()
    private let followers = Followers()
    private var measuring: Task<Void, Never>?

    private init() {
        value = WindowsTextScale(factor: settings.textScaleFactor)
        settings.textScaleFactorChanged.addHandler { @Sendable _, _ in
            Task { @MainActor in TextScale.shared.changed() }
        }
    }

    func follow(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        followers.add(owner, changed: changed)
    }

    private func changed() {
        measuring?.cancel()
        measuring = Task {
            try? await Task.sleep(for: Self.settling)
            guard !Task.isCancelled else { return }
            value = WindowsTextScale(factor: settings.textScaleFactor)
            QAEventLog.shared.write("text size: measured again at \(Int((value.factor * 100).rounded()))%")
            followers.tell()
        }
    }
}
