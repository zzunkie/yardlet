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
      window.addEventListener('click', (event) => {
        const link = event.target instanceof Element ? event.target.closest('a[href]') : null;
        const place = link && !event.defaultPrevented ? link.getAttribute('href').trim() : '';
        if (!place.startsWith('#')) { return; }
        event.preventDefault();
        let name = place.slice(1);
        try { name = decodeURIComponent(name); } catch (error) {}
        const target = name && (document.getElementById(name) || document.getElementsByName(name)[0]);
        if (target) { target.scrollIntoView(); } else if (!name || name === 'top') { window.scrollTo(0, 0); }
      });
    })();
    """
}
