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

    static func wraps(from place: Place, to target: Place, by offset: Int) -> Bool {
        offset > 0 ? (target.list, target.row) <= (place.list, place.row) : (target.list, target.row) >= (place.list, place.row)
    }

    static func edge(of keys: [String], isLast: Bool) -> Int? {
        isLast ? keys.lastIndex { !$0.hasPrefix("family:") } : keys.firstIndex { !$0.hasPrefix("family:") }
    }

    static func far(from start: Place, isLast: Bool, isPage: Bool, in lists: [[String]]) -> Place? {
        let ends = lists.enumerated().compactMap { list, keys in edge(of: keys, isLast: isLast).map { Place(list: list, row: $0) } }
        guard isPage else { return isLast ? ends.last : ends.first }
        return isLast ? ends.first { ($0.list, $0.row) > (start.list, start.row) }
            : ends.last { ($0.list, $0.row) < (start.list, start.row) }
    }

    @MainActor private static var stepped: (row: ListViewItem, opens: Bool)?
    @MainActor private static var steppedAt: ContinuousClock.Instant?

    @MainActor
    static func holdsKeyboard(in part: UIElement?) -> Bool {
        guard let stepped, stepped.row.focusState == .keyboard, stepped.row.isSelected || !stepped.opens else { return false }
        guard let window = TaskKeys.window(of: part) else { return true }
        return window == TaskKeys.window(of: stepped.row)
    }

    @MainActor static var hasJustStepped: Bool {
        steppedAt.map { ContinuousClock.now - $0 < .milliseconds(500) } ?? false
    }

    @MainActor
    static func forget() { stepped = nil }

    @MainActor
    static func step(to row: ListViewItem, opens: Bool) {
        stepped = (row, opens)
        steppedAt = .now
        _ = try? row.focus(.keyboard)
    }

    @MainActor
    static func follow(_ panel: UIElement, takesEnter: @escaping @MainActor () -> Bool = { true },
                       lists: @escaping @MainActor () -> [SidebarList]) {
        panel.previewKeyDown.addHandler { _, args in
            guard let args, [.up, .down, .enter, .home, .end, .pageUp, .pageDown].contains(args.key),
                  !TaskKeys.isControlDown, args.key != .enter || !TaskKeys.isShiftDown, !TaskKeys.isAltDown,
                  let row = args.originalSource as? ListViewItem else { return }
            let lists = lists()
            for (index, list) in lists.enumerated() {
                guard let place = list.index(of: row) else { continue }
                guard [.up, .down, .enter].contains(args.key) else {
                    args.handled = true
                    let start = Place(list: index, row: place), isPage = [.pageUp, .pageDown].contains(args.key)
                    let next = {
                        far(from: start, isLast: [.end, .pageDown].contains(args.key), isPage: isPage, in: lists.map(\.keys))
                    }
                    if args.key == .end { _ = lists.last?.makeMore(true) }
                    var target = next()
                    if target == nil, args.key == .pageDown, lists.last?.makeMore(false) == true { target = next() }
                    if let target { lists[target.list].step(to: target.row) }
                    return
                }
                guard args.key != .enter else {
                    args.handled = true
                    if !args.keyStatus.wasKeyDown, takesEnter() { list.enter(place) }
                    return
                }
                let start = Place(list: index, row: place), offset = args.key == .down ? 1 : -1
                guard var target = target(from: start, by: offset, in: lists.map(\.keys)) else { return }
                if wraps(from: start, to: target, by: offset), lists.last?.makeMore(offset < 0) == true {
                    target = self.target(from: start, by: offset, in: lists.map(\.keys)) ?? target
                }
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

    func isGone(from lists: [SidebarList]) -> Bool { !lists.contains { $0.keys.contains(key) } }

    func restore(in lists: [SidebarList]) -> ListViewItem? {
        let rows = lists.flatMap(\.listed)
        guard let last = rows.last else { return nil }
        let row = (rows.first { $0.key == key } ?? (rows.indices.contains(index) ? rows[index] : last)).view
        guard row.focusState == .unfocused else { return nil }
        try? row.updateLayout()
        return WindowKeyboard.give(state, to: row) ? row : nil
    }
}

@MainActor
struct SidebarStop {
    let key: String
    let button: Button
    var next: @MainActor () -> Control? = { nil }
}

@MainActor
struct SidebarHeldStop {
    private let key: String
    private let state: FocusState

    init?(in stops: [SidebarStop]) {
        guard let stop = stops.first(where: { $0.button.focusState != .unfocused }) else { return nil }
        key = stop.key
        state = stop.button.focusState
    }

    func restore(in stops: [SidebarStop]) -> Bool {
        guard let stop = stops.first(where: { $0.key == key }) else { return false }
        let stays = stop.button.visibility == .visible
        let control: Control? = stays ? stop.button : stop.next()
        guard let control, control.focusState == .unfocused else { return false }
        try? control.updateLayout()
        control.focusInPlace(state)
        return !stays
    }
}

@MainActor
final class SidebarReveal {
    private let scroller: ScrollViewer
    private let content: UIElement
    private let list: @MainActor () -> SidebarList?
    private var isWanted = false
    private var looks = 0
    private var isScrolling = false

    init(in scroller: ScrollViewer, content: UIElement, list: @escaping @MainActor () -> SidebarList?) {
        self.scroller = scroller
        self.content = content
        self.list = list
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
        looks = 0
        rowsChanged()
    }

    func stop() { isWanted = false }

    func rowsChanged() {
        guard isWanted else { return }
        Task { @MainActor [weak self] in self?.show() }
    }

    private func show() {
        guard isWanted, let list = list(), let row = list.chosenRow else { return }
        try? scroller.updateLayout()
        let viewport = scroller.viewportHeight
        guard viewport > 0 else { return }
        let isDrawn = row.actualHeight > 0 && (try? VisualTreeHelper.getParent(row)) != nil
        guard let place = isDrawn ? place(of: row) : list.expectedPlace(place(of: list.view)) else { return lookAgain() }
        if isDrawn { isWanted = false } else { lookAgain() }
        guard let offset = Self.offset(showing: place.top, height: place.height, in: viewport, from: scroller.verticalOffset)
        else { return }
        _ = try? scroller.changeView(nil, offset, nil, true)
        QAEventLog.shared.write("sidebar: scrolled to the shown task")
    }

    private func place(of element: FrameworkElement) -> (top: Double, height: Double)? {
        guard element.actualHeight > 0,
              let top = try? element.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0)).y else { return nil }
        return (Double(top), element.actualHeight)
    }

    private func lookAgain() {
        looks += 1
        guard looks < Self.mostLooks else { return isWanted = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.show()
        }
    }

    private static let mostLooks = 20

    nonisolated static func offset(showing top: Double, height: Double, in viewport: Double, from offset: Double) -> Double? {
        let gap = 4.0
        if top < offset { return max(0, top - gap) }
        if top + height > offset + viewport { return top + height - viewport + gap }
        return nil
    }
}
