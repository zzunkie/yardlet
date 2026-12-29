import Foundation
@preconcurrency import WebView2Core

@MainActor
final class WebPageMenu {
    struct Offer {
        enum Place { case first, afterEditing, last }

        let place: Place
        let title: String
        let children: [Offer]
        let choose: @MainActor () -> Void

        init(place: Place, title: String, children: [Offer] = [], choose: @escaping @MainActor () -> Void = {}) {
            self.place = place
            self.title = title
            self.children = children
            self.choose = choose
        }

        var label: String { title.replacingOccurrences(of: "&", with: "&&") }
    }

    struct Entry: Equatable {
        var name: String
        var isLine = false
    }

    nonisolated static let ownLinkName = "openLinkInNewWindow"
    var offers: (BrowserContextMenu) -> [Offer] = { _ in [] }
    private var held: [CoreWebView2ContextMenuItem] = []

    func fill(_ args: CoreWebView2ContextMenuRequestedEventArgs, in environment: CoreWebView2Environment) {
        held = []
        guard let items = args.menuItems, let target = args.contextMenuTarget else { return }
        let offers = self.offers(BrowserContextMenu(target))
        guard !offers.isEmpty else { return }
        if offers.contains(where: { $0.place == .first }) {
            for index in (0..<items.size).reversed() where items.getAt(index)?.name == Self.ownLinkName { items.removeAt(index) }
        }
        let entries = (0..<items.size).map { index in
            let item = items.getAt(index)
            return Entry(name: item?.name ?? "", isLine: item?.kind == .separator)
        }
        for (place, spot) in Self.spots(in: entries).reversed() {
            var added = offers.filter { $0.place == place }.compactMap { item($0, in: environment) }
            guard !added.isEmpty else { continue }
            if place == .last, let line = try? environment.createContextMenuItem("", nil, .separator) {
                if spot == entries.count { added.insert(line, at: 0) } else { added.append(line) }
            }
            for item in added.reversed() { items.insertAt(UInt32(spot), item) }
        }
    }

    nonisolated static func spots(in entries: [Entry]) -> [(place: Offer.Place, index: Int)] {
        let copy = entries.firstIndex { $0.name == "copy" }
        let line = copy.flatMap { copy in entries[copy...].firstIndex(where: \.isLine) }
        let end = entries.firstIndex { $0.name == "inspectElement" } ?? entries.count
        return [(.first, 0), (.afterEditing, min(copy == nil ? 0 : line ?? end, end)), (.last, end)]
    }

    private func item(_ offer: Offer, in environment: CoreWebView2Environment) -> CoreWebView2ContextMenuItem? {
        let kind: CoreWebView2ContextMenuItemKind = offer.children.isEmpty ? .command : .submenu
        guard let item = try? environment.createContextMenuItem(offer.label, nil, kind) else { return nil }
        for child in offer.children.compactMap({ self.item($0, in: environment) }) { item.children.append(child) }
        if offer.children.isEmpty { item.customItemSelected.addHandler { _, _ in offer.choose() } }
        held.append(item)
        return item
    }
}

private extension BrowserContextMenu {
    init(_ target: CoreWebView2ContextMenuTarget) {
        self.init(id: 0, x: 0, y: 0, items: [], linkURL: target.hasLinkUri ? target.linkUri : nil,
                  sourceURL: target.hasSourceUri ? target.sourceUri : nil,
                  selectionText: target.hasSelection ? target.selectionText : nil,
                  isImage: target.kind == .image, isEditable: target.isEditable)
    }
}
