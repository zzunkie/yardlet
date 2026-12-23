import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

struct ConversationLinks {
    var runInTerminal: (@MainActor (String) -> Void)?
    var openInPanel: (@MainActor (URL) -> Void)?

    static func isPage(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    @MainActor
    func open(_ url: URL) {
        if let openInPanel, Self.isPage(url) { openInPanel(url) } else { WindowsBrowser.openLink(url) }
    }

    @MainActor
    func menu(for url: URL) -> MenuFlyout {
        let menu = MenuFlyout()
        if Self.isPage(url) {
            if let openInPanel {
                menu.items.append(TaskActions.item(L10n.string("Open in the browser panel")) { openInPanel(url) })
            }
            menu.items.append(TaskActions.item(L10n.string("Open in default browser")) { WindowsBrowser.openLink(url) })
            menu.items.append(MenuFlyoutSeparator())
        }
        menu.items.append(TaskActions.item(L10n.string("Copy link")) { _ = ConversationStyle.copy(url.absoluteString) })
        return menu
    }

    @MainActor
    func offerMenu(on block: TextBlock, for links: [(place: Hyperlink, url: URL)]) {
        guard !links.isEmpty else { return }
        block.contextRequested.addHandler { sender, args in
            guard let block = sender as? TextBlock, let args else { return }
            var point = WindowsFoundation.Point(x: 0, y: 0)
            guard (try? args.tryGetPosition(block, &point)) == true,
                  let link = links.first(where: { Self.covers($0.place, point) }) else { return }
            args.handled = true
            let options = FlyoutShowOptions()
            options.position = point
            try? menu(for: link.url).showAt(block, options)
        }
    }

    @MainActor
    private static func covers(_ link: Hyperlink, _ point: WindowsFoundation.Point) -> Bool {
        guard let start = link.contentStart, let end = link.contentEnd else { return false }
        var last: WindowsFoundation.Rect?
        for offset in 0...max(0, end.offset - start.offset) {
            guard let place = try? start.getPositionAtOffset(offset, .forward),
                  let next = try? place.getCharacterRect(.forward) else { continue }
            if let last, abs(last.y - next.y) < 1, point.y >= last.y, point.y <= last.y + last.height,
               point.x >= min(last.x, next.x), point.x <= max(last.x, next.x) { return true }
            last = next
        }
        return false
    }
}
