import UWP
import WindowsFoundation
import WinUI

enum SidebarRowSteps {
    struct Place: Equatable {
        let list: Int
        let row: Int
    }

    static func target(from place: Place, by offset: Int, in lists: [[String]]) -> Place? {
        let rows = lists.enumerated().flatMap { list, keys in
            keys.indices.filter { !keys[$0].hasPrefix("family:") }.map { Place(list: list, row: $0) }
        }
        guard !rows.isEmpty, offset != 0 else { return nil }
        let before = rows.count { ($0.list, $0.row) < (place.list, place.row) }
        let next = offset > 0 ? before + (rows.contains(place) ? 1 : 0) : before - 1
        return rows[(next + rows.count) % rows.count]
    }

    @MainActor private static var stepped: ListViewItem?

    @MainActor static var holdsKeyboard: Bool { stepped?.focusState == .keyboard }

    @MainActor
    static func step(to row: ListViewItem) {
        stepped = row
        _ = try? row.focus(.keyboard)
    }

    @MainActor
    static func follow(_ panel: UIElement, lists: @escaping @MainActor () -> [SidebarList]) {
        panel.previewKeyDown.addHandler { _, args in
            guard let args, args.key == .up || args.key == .down,
                  !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown,
                  let row = args.originalSource as? ListViewItem else { return }
            let lists = lists()
            for (index, list) in lists.enumerated() {
                guard let place = list.index(of: row) else { continue }
                guard let target = target(from: Place(list: index, row: place), by: args.key == .down ? 1 : -1,
                                          in: lists.map(\.keys)) else { return }
                args.handled = true
                lists[target.list].step(to: target.row)
                return
            }
        }
    }
}

@MainActor
struct SidebarHeldRow {
    private let key: String
    private let index: Int
    private let state: FocusState

    init?(in lists: [SidebarList]) {
        let rows = lists.flatMap(\.listed)
        guard let index = rows.firstIndex(where: { $0.view.focusState != .unfocused }) else { return nil }
        self.index = index
        key = rows[index].key
        state = rows[index].view.focusState
    }

    func restore(in lists: [SidebarList]) {
        let rows = lists.flatMap(\.listed)
        guard let last = rows.last else { return }
        let row = (rows.first { $0.key == key } ?? (rows.indices.contains(index) ? rows[index] : last)).view
        guard row.focusState == .unfocused else { return }
        try? row.updateLayout()
        _ = try? row.focus(state)
    }
}

@MainActor
final class SidebarReveal {
    private let scroller: ScrollViewer
    private let content: UIElement
    private let row: @MainActor () -> FrameworkElement?
    private var isWanted = false
    private var isScrolling = false

    init(in scroller: ScrollViewer, content: UIElement, row: @escaping @MainActor () -> FrameworkElement?) {
        self.scroller = scroller
        self.content = content
        self.row = row
        scroller.viewChanged.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            self.isScrolling = args.isIntermediate
            if args.isIntermediate { self.isWanted = false }
        }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.rowsChanged() }
        scroller.unloaded.addHandler { [weak self] _, _ in self?.isScrolling = false }
    }

    func start() {
        guard !isScrolling else { return }
        isWanted = true
        rowsChanged()
    }

    func stop() { isWanted = false }

    func rowsChanged() {
        guard isWanted else { return }
        Task { @MainActor [weak self] in self?.show() }
    }

    private func show() {
        guard isWanted, let row = row() else { return }
        try? scroller.updateLayout()
        let viewport = scroller.viewportHeight
        guard viewport > 0, row.actualHeight > 0,
              let top = try? row.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0)).y else { return }
        isWanted = false
        guard let offset = Self.offset(showing: Double(top), height: row.actualHeight, in: viewport, from: scroller.verticalOffset)
        else { return }
        _ = try? scroller.changeView(nil, offset, nil, true)
        QAEventLog.shared.write("sidebar: scrolled to the shown task")
    }

    nonisolated static func offset(showing top: Double, height: Double, in viewport: Double, from offset: Double) -> Double? {
        let gap = 4.0
        if top < offset { return max(0, top - gap) }
        if top + height > offset + viewport { return top + height - viewport + gap }
        return nil
    }
}
