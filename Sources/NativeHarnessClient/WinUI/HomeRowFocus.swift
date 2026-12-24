import WinUI

@MainActor
struct HomeRowFocus {
    struct Row {
        var key: String
        var button: Button
    }

    private let row: Row
    private let index: Int
    private let state: FocusState

    init?(in rows: [Row]) {
        guard let index = rows.firstIndex(where: { $0.button.focusState != .unfocused }) else { return nil }
        self.index = index
        row = rows[index]
        state = row.button.focusState
    }

    func restore(in rows: [Row]) {
        guard !rows.isEmpty else { return }
        let next = (rows.first { $0.key == row.key } ?? rows[min(index, rows.count - 1)]).button
        guard next !== row.button || next.focusState == .unfocused else { return }
        try? next.updateLayout()
        _ = try? next.focus(state)
    }
}
