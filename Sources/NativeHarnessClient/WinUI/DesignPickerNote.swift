import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class DesignPickerNote {
    let view = StackPanel()
    private let width: Double
    private let line = Border()
    private var shown: DesignPickerSwitch.Note?
    private(set) var height: Double = 0

    init(width: Double) {
        self.width = width
        line.padding = DesignParts.sides(16, 10)
        view.children.append(DesignParts.rule())
        view.children.append(line)
        view.visibility = .collapsed
    }

    func show(_ next: DesignPickerSwitch.Note?) {
        guard next != shown else { return }
        shown = next
        view.visibility = next == nil ? .collapsed : .visible
        guard let next else {
            height = 0
            return
        }
        let words = ConversationStyle.prose(next.text, size: DesignParts.captionSize, tone: .secondary, selectable: false)
        if let icon = HarnessIcon.element(for: next.harness, size: 14) {
            line.child = ConversationStyle.line(icon, words, spacing: 8)
        } else {
            line.child = words
        }
        try? view.measure(Size(width: Float(width), height: .infinity))
        height = Double(view.desiredSize.height)
        if view.isLoaded { ScreenReader.say(next.text, from: view) }
    }
}
