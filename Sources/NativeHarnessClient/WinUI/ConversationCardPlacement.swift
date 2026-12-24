import WinUI

@MainActor
enum ConversationCardPlacement {
    static func claim(_ view: UIElement, for panel: StackPanel, from host: StackPanel?) -> StackPanel {
        if let host, host !== panel {
            var index: UInt32 = 0
            if host.children.indexOf(view, &index) { host.children.removeAt(index) }
        }
        return panel
    }

    static func place(_ view: UIElement, in panel: StackPanel, from host: StackPanel?) -> StackPanel {
        let panel = claim(view, for: panel, from: host)
        var index: UInt32 = 0
        if panel.children.indexOf(view, &index) {
            if index + 1 == panel.children.size { return panel }
            panel.children.removeAt(index)
        }
        panel.children.append(view)
        return panel
    }
}

@MainActor
extension FrameworkElement {
    func onLeavingPage(_ rest: @escaping @MainActor () -> Void) {
        unloaded.addHandler { sender, _ in
            guard (sender as? FrameworkElement)?.isLoaded != true else { return }
            rest()
        }
    }
}

@MainActor
struct HeldFocus {
    private let field: Control
    private let selection: (start: Int32, length: Int32)?

    init?(_ fields: [Control]) {
        guard let field = fields.first(where: { $0.focusState != .unfocused }) else { return nil }
        self.field = field
        selection = (field as? TextBox).map { ($0.selectionStart, $0.selectionLength) }
    }

    func restore() {
        guard field.focusState == .unfocused, field.xamlRoot != nil else { return }
        _ = try? field.focus(.programmatic)
        guard let box = field as? TextBox, let selection else { return }
        box.selectionStart = selection.start
        box.selectionLength = selection.length
    }
}

extension StackPanel {
    func keepChildren(_ next: [UIElement], shown: [UIElement]) {
        var wanted = Set<ObjectIdentifier>()
        let next = next.filter { wanted.insert(ObjectIdentifier($0)).inserted }
        var kept: [UIElement] = []
        if self.children.size == UInt32(shown.count) {
            for (index, old) in shown.enumerated().reversed() where !wanted.contains(ObjectIdentifier(old)) {
                self.children.removeAt(UInt32(index))
            }
            kept = shown.filter { wanted.contains(ObjectIdentifier($0)) }
        } else {
            for old in shown {
                var index: UInt32 = 0
                guard self.children.indexOf(old, &index) else { continue }
                if wanted.contains(ObjectIdentifier(old)) { kept.append(old) } else { self.children.removeAt(index) }
            }
        }
        var keptIndex = 0
        for (position, element) in next.enumerated() {
            if keptIndex < kept.count, kept[keptIndex] === element {
                keptIndex += 1
                continue
            }
            if let later = kept[keptIndex...].firstIndex(where: { $0 === element }) {
                var index: UInt32 = 0
                if self.children.indexOf(element, &index) { self.children.removeAt(index) }
                kept.remove(at: later)
            }
            self.children.insertAt(UInt32(position), element)
        }
        while self.children.size > UInt32(next.count) { self.children.removeAtEnd() }
    }
}
