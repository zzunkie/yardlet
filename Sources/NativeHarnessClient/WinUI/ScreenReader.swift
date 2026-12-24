import WinUI

@MainActor
enum ScreenReader {
    static func say(_ words: String, from element: UIElement) {
        guard !words.isEmpty, let peer = try? FrameworkElementAutomationPeer.createPeerForElement(element) else { return }
        try? peer.raiseNotificationEvent(.other, .mostRecent, words, "words")
    }
}
