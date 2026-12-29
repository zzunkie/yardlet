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

    func followNearness(within distance: Double, _ moved: @escaping @MainActor (_ isNear: Bool) -> Void) {
        let last = LastNearness()
        effectiveViewportChanged.addHandler { sender, args in
            guard let sender, let args else { return }
            last.isNear = args.bringIntoViewDistanceY < sender.actualHeight + distance
            moved(last.isNear)
        }
        loaded.addHandler { _, _ in
            if last.isNear { moved(true) }
        }
        onLeavingPage { moved(false) }
    }
}

@MainActor
private final class LastNearness {
    var isNear = false
}

@MainActor
struct HeldFocus {
    private let find: @MainActor () -> Control?
    private let selection: (start: Int32, length: Int32)?

    init?(_ fields: [Control], redrawn: (@MainActor () -> [Control])? = nil) {
        guard let index = fields.firstIndex(where: { $0.focusState != .unfocused }) else { return nil }
        let field = fields[index], count = fields.count
        find = {
            guard let redrawn else { return field }
            let next = redrawn()
            return next.count == count ? next[index] : nil
        }
        selection = (field as? TextBox).map { ($0.selectionStart, $0.selectionLength) }
    }

    @discardableResult
    func restore() -> Bool {
        guard let field = find(), field.xamlRoot != nil else { return false }
        guard field.focusState == .unfocused, !WindowKeyboard.waits(for: field, { restore() }) else { return true }
        let isGiven = (try? field.focus(.programmatic)) == true
        if let box = field as? TextBox, let selection {
            box.selectionStart = selection.start
            box.selectionLength = selection.length
        }
        return isGiven
    }
}

@MainActor
struct MovedFocus {
    private let element: UIElement
    private let state: FocusState
    private let typed: (start: Int32, length: Int32)?
    private let selected: (start: TextPointer, end: TextPointer)?

    init?(_ element: UIElement?) {
        guard let element, element.focusState != .unfocused else { return nil }
        self.element = element
        state = element.focusState
        typed = (element as? TextBox).map { ($0.selectionStart, $0.selectionLength) }
        selected = (element as? TextBlock).flatMap { block in
            guard !block.selectedText.isEmpty, let start = block.selectionStart, let end = block.selectionEnd else { return nil }
            return (start, end)
        }
    }

    func restore() {
        guard element.focusState == .unfocused, !WindowKeyboard.waits(for: element, { restore() }) else { return }
        element.focusInPlace(state)
        if let box = element as? TextBox, let typed {
            box.selectionStart = typed.start
            box.selectionLength = typed.length
        }
        if let block = element as? TextBlock, let selected, block.selectedText.isEmpty {
            try? block.updateLayout()
            try? block.select(selected.start, selected.end)
        }
    }
}

@MainActor
extension UIElement {
    func focusInPlace(_ state: FocusState) {
        guard !WindowKeyboard.waits(for: self, { self.focusInPlace(state) }) else { return }
        holdStill { _ = try? focus(state) }
    }

    func holdStill(during step: () -> Void) {
        let still = bringIntoViewRequested.addHandler { _, args in args?.handled = true }
        step()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            withExtendedLifetime(self) { still.dispose() }
        }
    }

    func leaveOutQuickPress() {
        let left = previewKeyDown.addHandler { _, args in
            if let args, args.key == .enter || args.key == .space { args.handled = true }
        }
        Task { @MainActor in
            try? await Task.sleep(for: PressOnce.pause)
            withExtendedLifetime(self) { left.dispose() }
        }
    }
}

extension WinUI.Panel {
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
