enum MailPageScript {
    static let page = """
    (() => {
      if (window !== window.top) { return; }
      const post = (text) => window.chrome.webview.postMessage(text);
      let width = 0, tries = 0;
      const tell = () => {
        const root = document.documentElement;
        if (!root || !document.body) { return; }
        width = window.innerWidth;
        root.style.overflowY = 'hidden';
        const height = Math.max(document.body.scrollHeight, root.getBoundingClientRect().height);
        post('h' + Math.ceil(height + (root.scrollWidth > root.clientWidth ? 16 : 0)));
      };
      document.addEventListener('DOMContentLoaded', tell);
      for (const event of ['load', 'error', 'toggle']) { window.addEventListener(event, tell, true); }
      window.addEventListener('resize', () => {
        const root = document.documentElement;
        if (window.innerWidth !== width) {
          tries = 0;
          tell();
        } else if (root.scrollHeight > window.innerHeight + 1) {
          tries += 1;
          if (tries < 3) { tell(); } else { root.style.overflowY = 'auto'; }
        }
      });
      \(PageScroll.script(hand: "post(text)"))
    })();
    """
}
