import Foundation
import WinUI

@MainActor
final class PageHold<Line> {
    var lineInView: @MainActor () -> Line? = { nil }
    var offset: @MainActor (Line) -> Double? = { _ in nil }
    var isDrawn: @MainActor (Line) -> Bool = { _ in true }
    var isWaiting: @MainActor () -> Bool = { false }
    var onReader: @MainActor () -> Void = {}
    private let scroller: ScrollViewer
    private var reading: ReadingPlace<Line>
    private var readerMoved = false
    private var looking: Task<Void, Never>?
    private var looksLeft = 0

    init(_ scroller: ScrollViewer, followsEnd: Bool) {
        self.scroller = scroller
        reading = ReadingPlace(followsEnd: followsEnd)
        scroller.unloaded.addHandler { [weak self] _, _ in self?.reading.stopsMoving() }
    }

    func takesHome(in content: FrameworkElement) {
        content.keyDown.addHandler { [weak self] _, args in self?.goesHome(args) }
        scroller.previewKeyDown.addHandler { [weak self] _, args in
            if self?.scroller.focusState != .unfocused { self?.goesHome(args) }
        }
    }

    var isResting: Bool { reading.isResting }
    var line: Line? { reading.line }
    var isStill: Bool { !reading.isMoving && !isUnderway }

    private var now: Double { scroller.verticalOffset }
    private var end: Double { scroller.scrollableHeight }
    private var isUnderway: Bool { reading.isUnderway(at: now, of: end) }

    func begin() { reading.begins() }
    func rest() { reading.rests() }
    func follow(end: Bool) { reading.follows(end: end) }
    func leaveEnd() { reading.leavesEnd() }
    func readerActs() { reading.readerActs() }
    func readerStands() { reading.readerStands(at: now, of: end) }
    func standStill() { reading.standsStill(at: now, of: end) }

    func notice(isMoving: Bool? = nil) {
        guard reading.stands(at: now, of: end, isMoving: isMoving) else { return }
        readerMoved = true
        onReader()
    }

    func scrolled(isMoving: Bool) -> Bool {
        notice(isMoving: isMoving)
        let byReader = readerMoved
        readerMoved = false
        if !isMoving, !isUnderway { take() }
        lookSoon()
        return byReader
    }

    func take() {
        if !isWaiting(), reading.needsLine(at: now, of: end) { reading.keeps(lineInView()) }
    }

    func columnChanges() {
        notice()
        take()
        reading.refits()
        lookSoon()
    }

    @discardableResult
    func keep() -> Bool {
        guard !isWaiting(), let place = reading.line.flatMap(offset) else { return false }
        change(to: reading.holds(at: place, from: now, of: end), animated: false)
        return true
    }

    func keep(_ line: Line?) -> Bool {
        if let line { reading.returns(to: line) }
        return keep()
    }

    func scroll(to offset: Double, animated: Bool = false) {
        change(to: reading.goes(to: offset, from: now, of: end, isAnimated: animated), animated: animated)
    }

    func scrollToEnd(animated: Bool = false) {
        if animated || !reading.yieldsEnd { scroll(to: end, animated: animated) }
    }

    private func goesHome(_ args: KeyRoutedEventArgs?) {
        guard let args, args.key == .home, !args.handled, !(args.originalSource is TextBox), !(args.originalSource is PasswordBox),
              !ComposerKeys.isShiftDown, !ComposerKeys.isAltDown else { return }
        args.handled = true
        reading.readerActs()
        let goes = try? scroller.changeView(nil, 0, nil, false)
        guard goes != true, !reading.isMoving, now > 1 else { return }
        _ = try? scroller.changeView(nil, now, nil, true)
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func change(to offset: Double?, animated: Bool) {
        guard let offset else { return }
        if (try? scroller.changeView(nil, offset, nil, !animated)) != true { reading.refused() }
    }

    func lookSoon() {
        looksLeft = 5
        guard looking == nil else { return }
        looking = Task { @MainActor [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(50)) } while self?.look() == true
        }
    }

    private func look() -> Bool {
        looksLeft -= 1
        notice()
        if !isWaiting() {
            let place = reading.looks(at: now, of: end, placeOf: offset)
            change(to: place, animated: false)
            if place == nil, !reading.isMoving, !isUnderway {
                if let line = reading.line, !isDrawn(line) { reading.forgetsLine() }
                take()
            }
        }
        guard looksLeft <= 0 else { return true }
        reading.quiets()
        if !reading.isMoving { take() }
        looking = nil
        return false
    }
}
