import WinUI

@MainActor
struct HeldChip {
    private let index: Int
    private let place: Int
    private let count: Int
    private let chips: Int
    private let state: FocusState

    init?(in chips: WinUI.Panel) {
        for index in 0..<Int(chips.children.size) {
            let controls = KeptKeyboard.controls(in: chips.children.getAt(UInt32(index)))
            guard let place = controls.firstIndex(where: { $0.focusState != .unfocused }) else { continue }
            self.index = index
            self.place = place
            count = controls.count
            self.chips = Int(chips.children.size)
            state = controls[place].focusState
            return
        }
        return nil
    }

    func returns(to chips: WinUI.Panel) -> Bool {
        let left = Int(chips.children.size)
        guard state != .pointer, let index = Self.heir(of: index, among: left) else { return false }
        let controls = KeptKeyboard.controls(in: chips.children.getAt(UInt32(index)))
        guard let next = controls.count == count ? controls[place] : controls.last else { return false }
        try? next.updateLayout()
        if left != self.chips || controls.count != count { next.leaveOutQuickPress() }
        return WindowKeyboard.give(state, to: next)
    }

    nonisolated static func heir(of index: Int, among count: Int) -> Int? {
        count == 0 ? nil : min(index, count - 1)
    }
}
