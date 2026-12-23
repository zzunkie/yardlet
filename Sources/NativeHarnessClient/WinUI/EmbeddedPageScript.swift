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
      if (typeof event.data.yardletWheel === 'number') { window.chrome.webview.postMessage('w' + event.data.yardletWheel); }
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

    static let wheel = """
    (() => {
      if (window === window.top) { return; }
      const scrolls = (element, down, isPage) => {
        if (element.scrollHeight <= element.clientHeight) { return false; }
        const style = getComputedStyle(element).overflowY;
        if (isPage ? /hidden|clip/.test(style) : !/auto|scroll|overlay/.test(style)) { return false; }
        return down ? Math.ceil(element.scrollTop + element.clientHeight) < element.scrollHeight : element.scrollTop > 0;
      };
      window.addEventListener('wheel', (event) => {
        if (event.defaultPrevented || event.ctrlKey || !event.deltaY) { return; }
        const down = event.deltaY > 0;
        for (const element of event.composedPath()) {
          if (element instanceof Element && element !== document.scrollingElement && element !== document.body
              && scrolls(element, down, false)) { return; }
        }
        if (document.scrollingElement && scrolls(document.scrollingElement, down, true)) { return; }
        const unit = event.deltaMode === 1 ? 40 : event.deltaMode === 2 ? window.innerHeight : 1;
        window.parent.postMessage({ yardletWheel: event.deltaY * unit }, '*');
      }, { passive: true });
    })();
    """
}
