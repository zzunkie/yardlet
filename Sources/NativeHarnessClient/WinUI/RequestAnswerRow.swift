import Foundation
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class RequestAnswerRow {
    @MainActor
    struct Item {
        let view: FrameworkElement
        var key: FrameworkElement?

        init(_ button: ContentControl) {
            view = button
            key = RequestParts.key(of: button)
        }

        init(_ waiting: WaitingButton, of button: ContentControl) {
            view = waiting.view
            key = RequestParts.key(of: button)
        }
    }

    private let leading: FrameworkElement?
    private let items: [Item]
    private let lastIsMain: Bool
    private var keyWidths: [Double]
    private var shown: RequestRowLayout?

    private init(leading: FrameworkElement?, items: [Item], lastIsMain: Bool) {
        self.leading = leading
        self.items = items
        self.lastIsMain = lastIsMain
        keyWidths = items.map { _ in 0 }
    }

    static func make(leading: FrameworkElement? = nil, _ items: [Item], lastIsMain: Bool = true) -> Grid {
        let row = RequestAnswerRow(leading: leading, items: items, lastIsMain: lastIsMain), view = Grid()
        view.rowSpacing = RequestRowLayout.gap
        if let leading {
            leading.horizontalAlignment = .left
            leading.verticalAlignment = .center
            view.children.append(leading)
        }
        for item in items {
            item.view.horizontalAlignment = .right
            item.view.verticalAlignment = .center
            view.children.append(item.view)
        }
        view.sizeChanged.addHandler { sender, _ in
            if let view = sender as? Grid { row.fit(in: view) }
        }
        row.watchParts()
        return view
    }

    private func watchParts() {
        for part in items.map(\.view) + (leading.map { [$0] } ?? []) {
            part.sizeChanged.addHandler { [weak self] sender, _ in
                if let view = (sender as? FrameworkElement)?.parent as? Grid { self?.fit(in: view) }
            }
        }
    }

    private func fit(in view: Grid) {
        let room = view.actualWidth
        guard room > 0 else { return }
        for (index, item) in items.enumerated() {
            guard let key = item.key, key.visibility == .visible else { continue }
            keyWidths[index] = Self.width(of: key) + RequestParts.keyGap
        }
        let widths = zip(items, keyWidths).map { item, key in
            Self.width(of: item.view) + (item.key?.visibility == .collapsed ? key : 0)
        }
        let isLeading = leading?.visibility == .visible
        let layout = RequestRowLayout(leading: isLeading ? leading.map { Self.width(of: $0) } : nil, buttons: widths,
                                      keys: keyWidths, lastIsMain: lastIsMain, room: room)
        if layout != shown {
            shown = layout
            place(layout, in: view)
        }
        try? view.invalidateMeasure()
    }

    private func place(_ layout: RequestRowLayout, in view: Grid) {
        view.rowDefinitions.clear()
        for _ in 0..<layout.lineCount {
            let line = RowDefinition()
            line.height = SidebarStyle.auto
            view.rowDefinitions.append(line)
        }
        for (item, place) in zip(items, layout.places) {
            item.key?.visibility = layout.showsKeys ? .visible : .collapsed
            try? Grid.setRow(item.view, Int32(place.line))
            item.view.horizontalAlignment = place.fills ? .stretch : .right
            item.view.margin = Thickness(left: 0, top: 0, right: place.end, bottom: 0)
        }
    }

    private static func width(of element: FrameworkElement) -> Double {
        try? element.measure(.init(width: .infinity, height: .infinity))
        return Double(element.desiredSize.width) - element.margin.left - element.margin.right
    }
}
