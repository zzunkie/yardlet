import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum DroppedWords {
    typealias Put = @MainActor (String, Point?) -> Void

    struct Edge: Equatable {
        var x: Double
        var top: Double
        var bottom: Double
    }

    @MainActor
    final class Composing {
        private var isOn = false

        init(of box: TextBox) {
            box.textCompositionStarted.addHandler { [weak self] _, _ in self?.isOn = true }
            box.textCompositionEnded.addHandler { [weak self] _, _ in self?.isOn = false }
            box.lostFocus.addHandler { [weak self] _, _ in self?.isOn = false }
        }

        func put(in box: TextBox?, reading: @escaping @MainActor (String) -> String = { $0 }) -> Put? {
            guard let box, box.isEnabled, !box.isReadOnly, !isOn else { return nil }
            return { words, point in DroppedWords.put(reading(words), at: point, in: box) }
        }
    }

    static func take(on box: TextBox, reading: @escaping @MainActor (String) -> String = { $0 }) {
        let composing = Composing(of: box)
        take(on: box) { sender in composing.put(in: sender as? TextBox, reading: reading) }
    }

    static func replace(in box: TextBox, reading: @escaping @MainActor (String) -> String = trimmed) {
        let composing = Composing(of: box)
        take(on: box) { sender in
            guard let box = sender as? TextBox, composing.put(in: box) != nil else { return nil }
            return { words, _ in put(reading(words), over: 0, box.text.utf16.count, in: box) }
        }
    }

    static func trimmed(_ words: String) -> String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func take(on element: UIElement, into target: @escaping @MainActor (Any?) -> Put?) {
        element.allowDrop = true
        element.dragEnter.addHandler { sender, args in _ = offer(args, to: target(sender)) }
        element.dragOver.addHandler { sender, args in _ = offer(args, to: target(sender)) }
        element.drop.addHandler { sender, args in
            if let element = sender as? UIElement { drop(args, on: element) { target(element) } }
        }
    }

    static func offer(_ args: DragEventArgs?, to target: Put?) -> DataPackageView? {
        guard let args, !args.handled, target != nil, let package = args.dataView,
              WindowsClipboard.holdsWords(package) else { return nil }
        args.acceptedOperation = .copy
        args.handled = true
        return package
    }

    static func drop(_ args: DragEventArgs?, on element: UIElement?, into target: @escaping @MainActor () -> Put?) {
        guard let args, let package = offer(args, to: target()) else { return }
        let point = element.flatMap { place(of: args, in: $0) }, waiting = try? args.getDeferral()
        Task {
            let words = await WindowsClipboard.words(in: package)
            try? waiting?.complete()
            give(words, at: point, to: target())
        }
    }

    static func give(_ words: String?, at point: Point?, to put: Put?) {
        guard let words, let put else { return refuse() }
        LocalRefusals.shared.clear(.attaching)
        put(YardletInstructionsSettings.normalizedNewlines(words), point)
    }

    static func refuse() {
        WindowsBeep.refuse(L10n.string("What you dropped could not be read, so nothing was attached."), about: .attaching)
    }

    static func place(of args: DragEventArgs, in element: UIElement) -> Point? {
        guard let point = try? args.getPosition(element), point.x >= 0, point.y >= 0,
              let part = element as? FrameworkElement, Double(point.x) <= part.actualWidth,
              Double(point.y) <= part.actualHeight else { return nil }
        return inText(point, of: element)
    }

    private static func inText(_ point: Point, of element: UIElement) -> Point {
        guard let scroller = DialogScale.part("ContentElement", of: element, depth: 4) as? ScrollViewer,
              let corner = try? scroller.transformToVisual(element)?.transformPoint(Point(x: 0, y: 0)) else { return point }
        return Point(x: point.x - corner.x - Float(scroller.padding.left - scroller.horizontalOffset),
                     y: point.y - corner.y - Float(scroller.padding.top - scroller.verticalOffset))
    }

    private static func put(_ words: String, at point: Point?, in box: TextBox) {
        let place = point.map { point in
            Self.place(at: CGPoint(x: Double(point.x), y: Double(point.y)), in: box.text as NSString) { index, isEnd in
                guard let edge = try? box.getRectFromCharacterIndex(Int32(index), isEnd) else { return nil }
                return Edge(x: Double(edge.x), top: Double(edge.y), bottom: Double(edge.y + edge.height))
            }
        } ?? Int(box.selectionStart + box.selectionLength)
        put(words, over: place, 0, in: box)
    }

    private static func put(_ words: String, over place: Int, _ length: Int, in box: TextBox) {
        let words = words.replacingOccurrences(of: "\n", with: box.acceptsReturn ? "\r" : " ")
        try? box.select(Int32(place), Int32(length))
        box.selectedText = words
        try? box.select(Int32(place + words.utf16.count), 0)
        _ = try? box.focus(.programmatic)
        QAEventLog.shared.write("text box: \(words.utf16.count) letters dropped at \(place)")
    }

    nonisolated static func place(at point: CGPoint, in text: NSString, edge: (_ index: Int, _ isEnd: Bool) -> Edge?) -> Int {
        var first = 0, end = text.length
        guard end > 0, let top = edge(0, false)?.top, let bottom = edge(end - 1, true)?.bottom else { return end }
        let endsWithLine = UnicodeScalar(text.character(at: end - 1)).map(CharacterSet.newlines.contains) == true
        let point = CGPoint(x: point.x, y: max(top, endsWithLine ? point.y : min(point.y, bottom - 0.5)))
        while first < end {
            let middle = (first + end) / 2
            guard let start = edge(middle, false) else { return text.length }
            if start.bottom <= point.y || (start.top <= point.y && start.x <= point.x) { first = middle + 1 } else { end = middle }
        }
        guard first > 0, let start = edge(first - 1, false) else { return 0 }
        let letter = text.rangeOfComposedCharacterSequence(at: first - 1)
        guard start.bottom > point.y else { return NSMaxRange(letter) }
        guard !text.substring(with: letter).contains(where: \.isNewline) else { return letter.location }
        let left = edge(letter.location, false)?.x ?? start.x, right = edge(NSMaxRange(letter) - 1, true)?.x ?? left
        return point.x - left > right - point.x ? NSMaxRange(letter) : letter.location
    }
}
