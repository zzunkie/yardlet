import WinUI

@MainActor
final class StillPlace {
    private let elements: [UIElement]
    private let dialog: ContentDialog?
    private var buttons: UIElement?
    private var turn = 0

    init(_ elements: [UIElement], in dialog: ContentDialog? = nil) {
        self.elements = elements
        self.dialog = dialog
    }

    func appear() {
        turn += 1
        let current = turn
        buttons = buttons ?? dialog.flatMap { DialogScale.part("CommandSpace", of: $0, depth: 6) }
        takePointer(false)
        Task {
            try? await Task.sleep(for: PressOnce.pause)
            if turn == current { takePointer(true) }
        }
    }

    private func takePointer(_ takes: Bool) {
        for element in elements + [buttons].compactMap({ $0 }) { element.isHitTestVisible = takes }
    }
}
