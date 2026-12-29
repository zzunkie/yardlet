import WindowsFoundation
import WinSDK
import WinUI

struct PassedKeyboard<Part: Equatable> {
    private var pass: (from: Part, to: Part, isOwed: Bool)?

    var taker: Part? { pass?.to }

    mutating func moved(from old: Part?, to new: Part?, toNext: Bool) {
        if toNext, let new, let from = first(old) {
            pass = (from, new, false)
        } else if pass?.to != new {
            pass = nil
        }
    }

    mutating func turnEnded() {
        if pass?.isOwed == false { pass = nil }
    }

    mutating func owe(unlessFrom gone: Part?) -> Bool {
        guard let from = pass?.from, gone == nil || from != gone else { return false }
        pass?.isOwed = true
        return true
    }

    mutating func giveBack() -> Part? {
        defer { pass = nil }
        return pass?.isOwed == true ? pass?.from : nil
    }

    private func first(_ old: Part?) -> Part? {
        guard let pass, old == nil || old == pass.to else { return old }
        return pass.from
    }
}

@MainActor
final class FailedPageKeyboard {
    private var passed = PassedKeyboard<DependencyObject>()
    private var watch: EventCleanup?
    private var keys: HWND?

    init(_ view: WebView2) {
        view.loaded.addHandler { [weak self] sender, _ in self?.follow((sender as? UIElement)?.xamlRoot?.content) }
        view.onLeavingPage { [weak self] in self?.stop() }
    }

    func stop() {
        watch?.dispose()
        watch = nil
    }

    private func follow(_ content: UIElement?) {
        stop()
        watch = content?.gettingFocus.addHandler { [weak self] sender, args in
            guard let self, let args else { return }
            let isNext = args.direction == .next && !TaskKeys.isTabDown
            self.passed.moved(from: args.oldFocusedElement, to: args.newFocusedElement, toNext: isNext)
            guard isNext, let content = sender as? UIElement else { return }
            self.keys = WindowKeyboard.isInAnotherWindow(than: content) ? GetFocus() : nil
            Task { @MainActor [weak self] in self?.passed.turnEnded() }
        }
    }

    func failed(_ view: WebView2, isGone: Bool) {
        guard passed.owe(unlessFrom: isGone ? view : nil), let taker = passed.taker as? UIElement else { return }
        let keys = keys
        Task { @MainActor in
            let give: @MainActor () -> Void = { _ = try? (self.passed.giveBack() as? UIElement)?.focus(.programmatic) }
            if let keys {
                give()
                SetFocus(keys)
            } else if WindowKeyboard.mayMove(in: taker, evenCovered: true, later: give) {
                give()
            }
        }
    }
}
