import Foundation

enum RemotePageKeys {
    enum Action: Equatable {
        case press(String)
        case copy, cut, paste
    }

    static func action(for press: TerminalKeys.Press, inField: Bool) -> Action? {
        guard !press.alt else { return nil }
        return editing(press) ?? name(press, inField: inField).map { .press($0) }
    }

    private static func editing(_ press: TerminalKeys.Press) -> Action? {
        switch (press.key, press.control, press.shift) {
        case (0x43, true, false), (0x2D, true, false): .copy
        case (0x58, true, false), (0x2E, false, true): .cut
        case (0x56, true, _), (0x2D, false, true): .paste
        case (0x41, true, false): .press("Meta+a")
        case (0x5A, true, false): .press("Meta+z")
        case (0x5A, true, true), (0x59, true, false): .press("Shift+Meta+z")
        default: nil
        }
    }

    private static func name(_ press: TerminalKeys.Press, inField: Bool) -> String? {
        let shift = press.shift ? "Shift+" : ""
        return switch (press.key, press.control) {
        case (0x0D, false): shift + "Enter"
        case (0x09, false): shift + "Tab"
        case (0x1B, false): "Escape"
        case (0x08, false): "Backspace"
        case (0x08, true): "Alt+Backspace"
        case (0x2E, false): "Delete"
        case (0x2E, true): "Alt+Delete"
        case (0x25, false): shift + "ArrowLeft"
        case (0x25, true): shift + "Alt+ArrowLeft"
        case (0x27, false): shift + "ArrowRight"
        case (0x27, true): shift + "Alt+ArrowRight"
        case (0x26, false): shift + "ArrowUp"
        case (0x28, false): shift + "ArrowDown"
        case (0x24, false) where inField: shift + "Meta+ArrowLeft"
        case (0x23, false) where inField: shift + "Meta+ArrowRight"
        case (0x24, true) where inField: shift + "Meta+ArrowUp"
        case (0x23, true) where inField: shift + "Meta+ArrowDown"
        case (0x24, _): "Home"
        case (0x23, _): "End"
        case (0x21, false): "PageUp"
        case (0x22, false): "PageDown"
        default: nil
        }
    }
}

struct RemotePageClicks {
    private var last: (time: ContinuousClock.Instant, x: Double, y: Double, count: Int)?

    mutating func count(x: Double, y: Double, at time: ContinuousClock.Instant = .now, within pause: Duration) -> Int {
        let follows = last.map { time - $0.time <= pause && abs(x - $0.x) <= 4 && abs(y - $0.y) <= 4 } ?? false
        let count = follows ? min((last?.count ?? 0) % 3 + 1, 3) : 1
        last = (time, x, y, count)
        return count
    }
}

struct RemotePageSheet {
    typealias Size = (width: Double, height: Double)

    private static let scrollBar = 10.0...20.0
    private var held: Size?
    var asked: Size?

    mutating func take(_ picture: Size, area: Size) { held = size(for: picture, area: area) }

    mutating func forget() { held = nil }

    func size(for picture: Size, area: Size) -> Size {
        guard !Self.fills(picture, area) else { return picture }
        if let asked {
            guard !Self.areAlike(picture, asked) else { return picture }
            let lacking = [asked.width - picture.width, asked.height - picture.height]
            if lacking.allSatisfy({ $0 > -1 && $0 <= RemoteTabBridge.widestScrollBar }) { return asked }
        }
        guard let held, Self.lacksOnlyBars(picture, of: held) else { return picture }
        return held
    }

    static func areAlike(_ one: Size, _ other: Size) -> Bool {
        abs(one.width - other.width) < 1 && abs(one.height - other.height) < 1
    }

    private static func lacksOnlyBars(_ picture: Size, of whole: Size) -> Bool {
        [whole.width - picture.width, whole.height - picture.height].allSatisfy { abs($0) < 0.5 || scrollBar.contains($0) }
    }

    private static func fills(_ picture: Size, _ area: Size) -> Bool {
        let fit = min(area.width / picture.width, area.height / picture.height)
        return area.width - picture.width * fit < 1 && area.height - picture.height * fit < 1
    }
}

struct RemotePageFit: Equatable {
    let left: Double
    let width: Double
    let height: Double
    private let wholeWidth: Double
    private let wholeHeight: Double

    init?(width: Double, height: Double, area: (width: Double, height: Double), sheet: RemotePageSheet = .init()) {
        guard width > 0, height > 0, area.width > 0, area.height > 0 else { return nil }
        let whole = sheet.size(for: (width, height), area: area)
        let fit = min(area.width / whole.width, area.height / whole.height)
        self.width = width * fit
        self.height = height * fit
        wholeWidth = max(whole.width, width) * fit
        wholeHeight = max(whole.height, height) * fit
        left = (area.width - whole.width * fit) / 2
    }

    func point(x: Double, y: Double) -> (x: Double, y: Double)? {
        x >= left && x <= left + wholeWidth && y >= 0 && y <= wholeHeight ? (x - left, y) : nil
    }
}
