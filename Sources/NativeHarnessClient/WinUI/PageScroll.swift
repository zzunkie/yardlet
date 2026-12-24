enum PageScroll: Equatable {
    enum Key: String {
        case up = "ArrowUp", down = "ArrowDown", pageUp = "PageUp", pageDown = "PageDown", home = "Home", end = "End"
    }

    private static let farthest = 2_000.0
    private static let line = 40.0

    case by(Double)
    case key(Key)

    init?(message: String) {
        let rest = String(message.dropFirst())
        switch message.first {
        case "w":
            guard let distance = Double(rest), distance.isFinite else { return nil }
            self = .by(min(max(distance, -Self.farthest), Self.farthest))
        case "k":
            guard let key = Key(rawValue: rest) else { return nil }
            self = .key(key)
        default:
            return nil
        }
    }

    func target(from start: Double, viewport: Double, end: Double) -> Double {
        let page = max(Self.line, viewport - Self.line)
        let target = switch self {
        case .by(let distance): start + distance
        case .key(.up): start - Self.line
        case .key(.down): start + Self.line
        case .key(.pageUp): start - page
        case .key(.pageDown): start + page
        case .key(.home): 0.0
        case .key(.end): end
        }
        return min(max(target, 0), max(end, 0))
    }

    static func script(hand: String) -> String {
        """
        const scrolls = (element, down, isPage) => {
            if (element.scrollHeight <= element.clientHeight) { return false; }
            const style = getComputedStyle(element).overflowY;
            if (isPage ? /hidden|clip/.test(style) : !/auto|scroll|overlay/.test(style)) { return false; }
            return down ? Math.ceil(element.scrollTop + element.clientHeight) < element.scrollHeight : element.scrollTop > 0;
          };
          const hasRoom = (path, down) => {
            const page = document.scrollingElement;
            return path.some((element) => element instanceof Element && element !== page && element !== document.body
                             && scrolls(element, down, false)) || Boolean(page) && scrolls(page, down, true);
          };
          const hand = (event, text) => setTimeout(() => { if (!event.defaultPrevented) { \(hand); } });
          window.addEventListener('wheel', (event) => {
            const down = event.deltaY > 0;
            if (event.ctrlKey || event.shiftKey || !event.deltaY || hasRoom(event.composedPath(), down)) { return; }
            if (event.deltaMode === 2) { return hand(event, down ? 'kPageDown' : 'kPageUp'); }
            hand(event, 'w' + event.deltaY * (event.deltaMode === 1 ? 40 : 1));
          }, { passive: true });
          const directions = { ArrowDown: true, PageDown: true, End: true, ArrowUp: false, PageUp: false, Home: false };
          const takes = (element, key) => {
            if (!(element instanceof Element)) { return false; }
            const name = element.localName;
            if (element.isContentEditable || /^(audio|select|textarea|video)$/.test(name)) { return true; }
            const isButton = name === 'button' || name === 'summary'
              || name === 'input' && /^(button|checkbox|color|file|image|reset|submit)$/.test(element.type);
            return isButton ? key === ' ' : name === 'input';
          };
          let pressed = [];
          window.addEventListener('mousedown', (event) => { pressed = event.composedPath(); }, { capture: true, passive: true });
          window.addEventListener('keydown', (event) => {
            const isSpace = event.key === ' ', path = event.composedPath();
            const key = isSpace ? (event.shiftKey ? 'PageUp' : 'PageDown') : event.key, down = directions[key];
            if (down === undefined || event.ctrlKey || event.altKey || event.metaKey || event.shiftKey && !isSpace
                || event.isComposing || takes(path[0], event.key)) { return; }
            const isOnPage = path[0] === document.body || path[0] === document.documentElement;
            if (!hasRoom(isOnPage ? pressed : path, down)) { hand(event, 'k' + key); }
          });
        """
    }
}
