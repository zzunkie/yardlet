import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CodeFont {
    static let shared = CodeFont()

    private(set) var value = WindowsCodeFont.current()
    private var characterShare: Double?
    private let followers = Followers()
    private var changes: (any NSObjectProtocol)?

    private init() {
        TextScale.shared.follow(self) { [weak self] in self?.tellFollowers() }
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { _ in
            Task { @MainActor in CodeFont.shared.read() }
        }
    }

    func follow(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        followers.add(owner, changed: changed)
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

    func shownSize(_ standard: Double) -> Double { TextScale.shared.value.size(size(standard)) }

    func height(_ standard: Double) -> Double { size(standard) * TextScale.shared.value.ratio(size(12)) }

    func family() -> FontFamily { FontFamily(value.families) }

    func apply(to block: TextBlock, size standard: Double) {
        block.fontFamily = family()
        block.fontSize = size(standard)
    }

    func characterWidth(_ standard: Double) -> Double {
        let share = characterShare ?? measuredShare()
        characterShare = share
        return shownSize(standard) * share
    }

    private func measuredShare() -> Double {
        let block = TextBlock()
        block.fontFamily = family()
        block.fontSize = 100
        block.isTextScaleFactorEnabled = false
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

    private func tellFollowers() {
        characterShare = nil
        followers.tell()
    }
}
