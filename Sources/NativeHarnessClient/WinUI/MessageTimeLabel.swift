import Foundation
import UWP
import WinUI

@MainActor
final class MessageTimeLabel {
    let view = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .tertiary, selectable: false, wraps: false)
    private var date: Date?

    init(_ date: Date? = nil) {
        view.verticalAlignment = .center
        ConversationStyle.steadyDigits(view)
        view.visibility = .collapsed
        show(date)
    }

    func show(_ date: Date?) {
        guard date != self.date else { return }
        self.date = date
        view.visibility = date == nil ? .collapsed : .visible
        guard let date else { return }
        let whole = date.formatted(date: .complete, time: .shortened)
        try? ToolTipService.setToolTip(view, whole)
        try? AutomationProperties.setName(view, whole)
        refresh()
    }

    func refresh() {
        guard let date, case let words = MessageTimeText.time(date), view.text != words else { return }
        view.text = words
    }
}
