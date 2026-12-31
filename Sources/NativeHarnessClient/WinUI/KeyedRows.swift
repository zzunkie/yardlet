import UWP
import WinUI

@MainActor
final class KeyedRows<Row: Equatable> {
    struct Entry: Equatable {
        var id: String
        var row: Row
    }

    let view = StackPanel()
    private let make: @MainActor (Entry) -> FrameworkElement
    private var drawn: [(entry: Entry, element: FrameworkElement)] = []

    init(spacing: Double, make: @escaping @MainActor (Entry) -> FrameworkElement) {
        self.make = make
        view.spacing = spacing
    }

    var elements: [(id: String, element: FrameworkElement)] { drawn.map { ($0.entry.id, $0.element) } }

    func show(_ entries: [Entry]) {
        var seen: Set<String> = []
        let entries = entries.filter { seen.insert($0.id).inserted }
        guard entries != drawn.map(\.entry) else { return }
        let kept = Dictionary(drawn.map { ($0.entry.id, $0) }, uniquingKeysWith: { first, _ in first })
        var focused: String?
        for old in drawn where (old.element as? Control)?.focusState ?? .unfocused != .unfocused { focused = old.entry.id }
        let next = entries.map { entry in
            if let old = kept[entry.id], old.entry == entry { return old }
            let element = make(entry)
            ScreenReader.gather(element)
            return (entry: entry, element: element)
        }
        view.keepChildren(next.map(\.element), shown: drawn.map(\.element))
        drawn = next
        guard let focused, let new = next.first(where: { $0.entry.id == focused }), kept[focused]?.element !== new.element
        else { return }
        try? view.updateLayout()
        WindowKeyboard.give(in: view) { [weak self] in self?.drawn.first { $0.entry.id == focused }?.element }
    }
}
