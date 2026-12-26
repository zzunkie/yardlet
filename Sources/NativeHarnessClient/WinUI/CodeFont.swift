import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CodeFont {
    static let shared = CodeFont()

    private struct Follower {
        weak var owner: AnyObject?
        let changed: @MainActor () -> Void
    }

    private static let settling: Swift.Duration = .milliseconds(500)
    private(set) var value = WindowsCodeFont.current()
    private var characterShare: Double?
    private var followers: [Follower] = []
    private var changes: (any NSObjectProtocol)?
    private let settings = UWP.UISettings()
    private var measuring: Task<Void, Never>?

    private init() {
        settings.textScaleFactorChanged.addHandler { @Sendable _, _ in
            Task { @MainActor in CodeFont.shared.textSizeChanged() }
        }
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { _ in
            Task { @MainActor in CodeFont.shared.read() }
        }
    }

    func follow(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        followers.removeAll { $0.owner == nil }
        followers.append(Follower(owner: owner, changed: changed))
    }

    func choose(name: String) {
        UserDefaults.yardlet.set(name, forKey: CodeFontPreference.nameKey)
        read()
    }

    func choose(size: String) {
        UserDefaults.yardlet.set(size, forKey: CodeFontPreference.sizeKey)
        read()
    }

    func size(_ standard: Double) -> Double { value.size(standard) }

    func family() -> FontFamily { FontFamily(value.families) }

    func apply(to block: TextBlock, size standard: Double) {
        block.fontFamily = family()
        block.fontSize = size(standard)
    }

    func characterWidth(_ standard: Double) -> Double {
        let share = characterShare ?? measuredShare()
        characterShare = share
        return size(standard) * share
    }

    private func measuredShare() -> Double {
        let block = TextBlock()
        block.fontFamily = family()
        block.fontSize = 100
        block.text = String(repeating: "0", count: 20)
        try? block.measure(.init(width: .infinity, height: .infinity))
        let share = Double(block.desiredSize.width) / 2_000
        return share > 0.2 ? share : 0.6
    }

    private func read() {
        let next = WindowsCodeFont.current()
        guard next != value else { return }
        value = next
        QAEventLog.shared.write("code font: \(next.name.isEmpty ? "system" : next.name) \(next.points)")
        tellFollowers()
    }

    private func textSizeChanged() {
        measuring?.cancel()
        measuring = Task {
            try? await Task.sleep(for: Self.settling)
            guard !Task.isCancelled else { return }
            QAEventLog.shared.write("code font: measured again for a text size of \(Int((settings.textScaleFactor * 100).rounded()))%")
            tellFollowers()
        }
    }

    private func tellFollowers() {
        characterShare = nil
        followers.removeAll { $0.owner == nil }
        for follower in followers { follower.changed() }
    }
}
