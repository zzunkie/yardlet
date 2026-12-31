import WinSDK
import WinUI

@MainActor
enum ScreenReader {
    enum Topic: String {
        case words, conversation, terminal
    }

    static func say(_ words: String, from element: UIElement, about topic: Topic = .words) {
        guard !words.isEmpty, let peer = peer(of: element) else { return }
        try? peer.raiseNotificationEvent(.other, topic == .conversation ? .all : .mostRecent, words, topic.rawValue)
    }

    static func gather(_ element: FrameworkElement) {
        guard element is Panel || element is Border,
              ((try? AutomationProperties.getName(element)) ?? "").isEmpty else { return }
        try? AutomationProperties.setName(element, " ")
        try? AutomationProperties.setName(element, "")
        try? AutomationProperties.setAccessibilityView(element, .raw)
    }

    private static func peer(of element: UIElement) -> AutomationPeer? {
        var next = element as? FrameworkElement
        while let element = next, element.visibility == .visible {
            if (try? AutomationProperties.getAccessibilityView(element)) != .raw,
               let peer = try? FrameworkElementAutomationPeer.createPeerForElement(element) { return peer }
            next = element.parent as? FrameworkElement
        }
        return nil
    }

    static var isListening: Bool {
        let events: [AutomationEvents] = [.automationFocusChanged, .propertyChanged, .liveRegionChanged]
        return events.contains { (try? AutomationPeer.listenerExists($0)) == true }
    }

    static func isInFront(_ element: UIElement) -> Bool {
        if QABackground.isOn { return true }
        guard let front = GetForegroundWindow(), let window = TaskKeys.window(of: element) else { return false }
        return window == UInt64(UInt(bitPattern: front))
    }
}
