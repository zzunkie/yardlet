@MainActor
enum EmbeddedPageScript {
    static let connector = shared + MCPAppBridge.outerScript(receiver: "yardletHost") + toView("""
        const frame = document.getElementById('view');
          if (frame && frame.contentWindow) { frame.contentWindow.postMessage(message, '*'); }
        """)

    static let visualization = shared + CodexVisualizationBridge.outerScript(receiver: "yardletHost") + toView(
        "const port = window.yardletVisualizationPort; if (port) { port.postMessage(message); }")

    private static let shared = """
    const yardletHost = {
      postMessage: (text) => window.chrome.webview.postMessage((navigator.userActivation.isActive ? '1' : '0') + text)
    };
    window.addEventListener('message', (event) => {
      const frame = document.getElementById('view');
      if (!frame || event.source !== frame.contentWindow || !event.data) { return; }
      const text = event.data.yardletScroll;
      if (typeof text === 'string' && /^[wk]/.test(text)) { window.chrome.webview.postMessage(text); }
    });

    """

    private static func toView(_ hand: String) -> String {
        """

        window.chrome.webview.addEventListener('message', (event) => {
          let message;
          try { message = JSON.parse(event.data); } catch (error) { return; }
          \(hand)
        });
        """
    }

    static let scrolling = """
    (() => {
      if (window === window.top) { return; }
      \(PageScroll.script(hand: "window.parent.postMessage({ yardletScroll: text }, '*')"))
    })();
    """
}
