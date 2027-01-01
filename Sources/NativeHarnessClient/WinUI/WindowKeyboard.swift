import WinSDK
import WinUI

@MainActor
enum WindowKeyboard {
    private static let settling = Duration.seconds(1)
    private static var waiting: [UInt64: KeyboardWish] = [:]
    private static var behind: Set<UInt64> = []
    private static var covered: Set<UInt64> = []
    private static var leftAlone: [UInt64: ContinuousClock.Instant] = [:]
    private static var presses = PersonPresses()
    private static var asks = KeyboardAsks()

    static func saw(_ message: MSG) -> Bool {
        guard message.message == UINT(WM_KEYDOWN) || message.message == UINT(WM_SYSKEYDOWN) else {
            presses.pressed(x: Int32(message.pt.x), y: Int32(message.pt.y), within: PressOnce.pause)
            return false
        }
        presses.took(Int32(truncatingIfNeeded: message.wParam), isHeld: message.lParam & 0x4000_0000 != 0,
                     isChord: TaskKeys.isControlDown || TaskKeys.isAltDown, within: PressOnce.pause)
        return true
    }

    static func pointerFocused() {
        if [VK_LBUTTON, VK_RBUTTON, VK_MBUTTON].contains(where: { GetAsyncKeyState($0) < 0 }) { pointerPressed() }
    }

    static func pointerPressed() {
        var place = POINT()
        GetCursorPos(&place)
        presses.pressed(x: Int32(place.x), y: Int32(place.y), within: PressOnce.pause)
    }

    static var hasBeenUsed: Bool { presses.count > 0 }

    static func justTook(_ key: Int32) -> Bool { presses.justTook(key, within: PressOnce.pause) }

    static func promise() -> KeyboardPromise { KeyboardPromise(after: presses, inPage: WebPageKeys.hasKeyboard) }

    static func promise(in window: UInt64) -> KeyboardPromise? { isLeftAlone(window) ? nil : promise() }

    static func holds(_ promise: KeyboardPromise?) -> Bool {
        promise?.holds(after: presses, inPage: WebPageKeys.hasKeyboard) == true
    }

    static func keeps(_ promise: KeyboardPromise?, in part: UIElement?, later: (@MainActor () -> Void)? = nil) -> Bool {
        guard holds(promise) else { return false }
        guard let window = TaskKeys.window(of: part), isInAnotherWindow(than: window) else { return true }
        if let later { waiting[window, default: KeyboardWish()].comes(later) }
        return false
    }

    static func ask(lasting limit: Duration? = nil) -> @MainActor () -> Void {
        let id = asks.begin(promise())
        let end: @MainActor (Duration) -> Void = { pause in
            Task { @MainActor in
                try? await Task.sleep(for: pause)
                asks.end(id)
            }
        }
        if let limit { end(limit) }
        return { end(settling) }
    }

    static var standing: KeyboardAsks.Standing { asks.standing(after: presses, inPage: WebPageKeys.hasKeyboard) }

    private static var lateReveal: ContinuousClock.Instant?

    static func noteReveal(of promise: KeyboardPromise) { lateReveal = holds(promise) ? nil : .now }

    static func takesLateReveal() -> Bool {
        defer { lateReveal = nil }
        return lateReveal.map { .now - $0 < settling } ?? false
    }

    static func leaveAlone(_ window: UInt64) { leftAlone[window] = .now }

    static func takeAgain(_ window: UInt64) { leftAlone[window] = nil }

    static func isLeftAlone(_ window: UInt64) -> Bool {
        leftAlone[window].map { .now - $0 < settling } ?? false
    }

    static func mayMove(in part: UIElement?, evenCovered: Bool = false, later: (@MainActor () -> Void)? = nil) -> Bool {
        guard let window = TaskKeys.window(of: part) else { return true }
        guard !isLeftAlone(window), evenCovered || !covered.contains(window) else { return false }
        guard isInAnotherWindow(than: window) else { return true }
        waiting[window, default: KeyboardWish()].comes(later)
        return false
    }

    static func waits(for part: UIElement, isNew: Bool = false, _ later: @escaping @MainActor () -> Void) -> Bool {
        guard let window = TaskKeys.window(of: part), isInAnotherWindow(than: window) else { return false }
        if isNew {
            waiting[window, default: KeyboardWish()].comes(later)
        } else {
            waiting[window, default: KeyboardWish()].returns(later)
        }
        return true
    }

    @discardableResult
    static func give(_ state: FocusState = .programmatic, to part: UIElement, isNew: Bool = false) -> Bool {
        waits(for: part, isNew: isNew) { give(state, to: part) } || (try? part.focus(state)) == true
    }

    static func give(_ state: FocusState = .programmatic, in view: UIElement, to part: @escaping @MainActor () -> UIElement?) {
        guard !waits(for: view, { give(state, in: view, to: part) }), let part = part() else { return }
        _ = try? part.focus(state)
    }

    static func cover(_ view: UIElement, _ isCovered: Bool) {
        guard let window = TaskKeys.window(of: view) else { return }
        if isCovered { covered.insert(window) } else { covered.remove(window) }
    }

    static func forget(_ window: UInt64) {
        waiting[window] = nil
        behind.remove(window)
        covered.remove(window)
        leftAlone[window] = nil
    }

    static func comesBehind(_ window: UInt64) {
        if !QABackground.isOn { behind.insert(window) }
    }

    static func comesTo(_ window: UInt64, by activation: WindowActivationState?) -> Bool {
        guard let activation, activation != .deactivated else { return false }
        behind.remove(window)
        guard let wish = waiting.removeValue(forKey: window), activation == .codeActivated else { return false }
        if let later = wish.later { Task { @MainActor in later() } }
        return wish.givesPage
    }

    static func isIn(_ window: UInt64) -> Bool { frontWindow == window }

    static func isInAnotherWindow(than part: UIElement) -> Bool {
        TaskKeys.window(of: part).map(isInAnotherWindow) ?? false
    }

    private static func isInAnotherWindow(than window: UInt64) -> Bool {
        behind.contains(window) || frontWindow.map { $0 != window } ?? false
    }

    static var frontWindow: UInt64? {
        guard let active = GetActiveWindow(), let front = GetAncestor(active, UINT(GA_ROOTOWNER)) else { return nil }
        return UInt64(UInt(bitPattern: front))
    }
}

extension WinUI.Control {
    @MainActor
    func takesKeyboardWhenShown() {
        loaded.addHandler { sender, _ in
            guard let control = sender as? WinUI.Control else { return }
            let asked = WindowKeyboard.promise()
            Task { @MainActor in
                if WindowKeyboard.holds(asked) { WindowKeyboard.give(to: control, isNew: true) }
            }
        }
    }
}

extension TextBox {
    @MainActor
    func takesKeyboardWithAllChosen() {
        loaded.addHandler { sender, _ in try? (sender as? TextBox)?.selectAll() }
        takesKeyboardWhenShown()
    }
}

@MainActor
private final class DialogArrival {
    var place = NewPlace()
    var beginning = DialogBeginning()
}

extension ContentDialog {
    @MainActor
    func begins(at place: @escaping @MainActor () -> Void) {
        let arrival = DialogArrival()
        let begin: @MainActor () -> Void = {
            guard arrival.beginning.promise == nil || WindowKeyboard.holds(arrival.beginning.promise) else { return }
            arrival.beginning.began(WindowKeyboard.promise())
            place()
        }
        opened.addHandler { _, _ in begin() }
        guard let shown = content as? FrameworkElement else { return }
        shown.loaded.addHandler { _, _ in Task { @MainActor in begin() } }
        shown.gotFocus.addHandler { _, args in
            guard (args?.originalSource as? UIElement)?.focusState == .programmatic,
                  WindowKeyboard.holds(arrival.beginning.promise), arrival.beginning.takesBack() else { return }
            place()
        }
    }

    @MainActor
    func leavesOutQuickPresses() {
        let arrival = DialogArrival()
        arrival.place.appear()
        opened.addHandler { _, _ in arrival.place.appear() }
        previewKeyDown.addHandler { _, args in
            guard let args, !arrival.place.takesPress, [.enter, .space, .escape].contains(args.key) else { return }
            args.handled = true
        }
        primaryButtonClick.addHandler { _, args in
            if !arrival.place.takesPress { args?.cancel = true }
        }
        closeButtonClick.addHandler { _, args in
            if !arrival.place.takesPress { args?.cancel = true }
        }
    }
}
