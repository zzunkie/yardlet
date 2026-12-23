enum MailPageScript {
    static let page = """
    (() => {
      if (window !== window.top) { return; }
      const post = (text) => window.chrome.webview.postMessage(text);
      let width = 0, tries = 0;
      const room = (down) => {
        const root = document.documentElement;
        return root.style.overflowY === 'auto'
          && (down ? Math.ceil(root.scrollTop + root.clientHeight) < root.scrollHeight : root.scrollTop > 0);
      };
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
      window.addEventListener('wheel', (event) => {
        if (event.ctrlKey || event.shiftKey || !event.deltaY || room(event.deltaY > 0)) { return; }
        const unit = event.deltaMode === 1 ? 40 : event.deltaMode === 2 ? 400 : 1;
        post('w' + event.deltaY * unit);
      }, { passive: true });
      const steps = { ArrowDown: 40, ArrowUp: -40, PageDown: 400, PageUp: -400, ' ': 400 };
      window.addEventListener('keydown', (event) => {
        const step = event.key === ' ' && event.shiftKey ? -400 : steps[event.key];
        if (event.ctrlKey || event.altKey || event.metaKey || !step || room(step > 0)) { return; }
        post('w' + step);
      });
    })();
    """
}
