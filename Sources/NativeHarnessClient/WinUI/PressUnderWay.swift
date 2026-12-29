import UWP
import WinUI

@MainActor
enum PressUnderWay {
    static func show(_ isUnderWay: Bool, on area: UIElement, as words: String = L10n.string("In progress")) {
        guard isUnderWay || area.opacity != 1 else { return }
        area.opacity = isUnderWay ? 0.5 : 1
        area.isHitTestVisible = !isUnderWay
        for control in KeptKeyboard.controls(in: area) {
            let old = (try? AutomationProperties.getItemStatus(control)) ?? ""
            let next = status(old, words, isUnderWay: isUnderWay)
            if next != old { try? AutomationProperties.setItemStatus(control, next) }
        }
    }

    static func isUnderWay(_ area: UIElement) -> Bool { !area.isHitTestVisible }

    nonisolated static func status(_ status: String, _ words: String, isUnderWay: Bool) -> String {
        let ending = ", " + words
        let own = status == words ? "" : status.hasSuffix(ending) ? String(status.dropLast(ending.count)) : status
        guard isUnderWay else { return own }
        return own.isEmpty ? words : own + ending
    }
}
