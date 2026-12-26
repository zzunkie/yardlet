import WinSDK
import WinUI

@MainActor
enum ScreenReader {
    enum Topic: String {
        case words, conversation, terminal
    }

    static func say(_ words: String, from element: UIElement, about topic: Topic = .words) {
        guard !words.isEmpty, let peer = try? FrameworkElementAutomationPeer.createPeerForElement(element) else { return }
        try? peer.raiseNotificationEvent(.other, topic == .conversation ? .all : .mostRecent, words, topic.rawValue)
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
