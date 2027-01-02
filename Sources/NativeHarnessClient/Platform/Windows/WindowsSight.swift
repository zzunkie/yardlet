import Foundation
import WinSDK

@MainActor
final class WindowsSight {
    static let shared = WindowsSight()

    enum Part { case task, panel }

    private struct Wait: Hashable {
        let window: UInt64
        let part: Part
        let id: Foundation.UUID
    }

    struct Absence: Equatable {
        var isLocked = false
        var isDisconnected = false
        var isDisplayOff = false

        var isAway: Bool { isLocked || isDisconnected || isDisplayOff }
        var reasons: String {
            [isLocked ? "locked" : nil, isDisconnected ? "disconnected" : nil, isDisplayOff ? "display off" : nil]
                .compactMap(\.self).joined(separator: ", ")
        }
    }

    private static let interval: Duration = .seconds(1)
    private static let inputInterval: Duration = .seconds(2)
    private static let inputGrace = 1.0
    private static let repeatInterval: Duration = .seconds(30)
    private let sees: @MainActor (UInt64) -> Bool
    private let mayBeUncovered: @MainActor (UInt64) -> Bool
    private var waiting: [Wait: @MainActor () -> Void] = [:]
    private var watch: Task<Void, Never>?
    private let idleSeconds: @MainActor () -> Double
    private let now: @MainActor () -> Double
    private var offSince = 0.0
    private var inputWatch: Task<Void, Never>?
    private let followers = Followers()
    private let repeatedly = Followers()
    private var repeating: Task<Void, Never>?
    private var isTold = false
    private var askedAway = false
    private var absence = Absence() {
        didSet { if absence != oldValue { tellSoon() } }
    }

    init(sees: @escaping @MainActor (UInt64) -> Bool = { WindowsSight.isSeen($0) },
         mayBeUncovered: @escaping @MainActor (UInt64) -> Bool = { WindowsSight.isOpen($0) },
         idleSeconds: @escaping @MainActor () -> Double = { WindowsIdleTime.seconds },
         now: @escaping @MainActor () -> Double = { Double(GetTickCount64()) / 1000 }) {
        self.sees = sees
        self.mayBeUncovered = mayBeUncovered
        self.idleSeconds = idleSeconds
        self.now = now
    }

    func whenSeen(_ window: UInt64, _ part: Part, _ id: Foundation.UUID, _ action: @escaping @MainActor () -> Void) {
        waiting[Wait(window: window, part: part, id: id)] = action
        follow()
    }

    func cameForward() {
        absence.isLocked = false
        absence.isDisconnected = false
        lookSoon()
    }

    func lookSoon() {
        guard !waiting.isEmpty else { return }
        Task { @MainActor in
            self.look()
            self.follow()
        }
    }

    func look() {
        let seen = Set(waiting.keys.map(\.window)).filter(sees)
        for (wait, action) in waiting where seen.contains(wait.window) {
            waiting[wait] = nil
            action()
        }
    }

    func forget(_ window: UInt64) {
        waiting = waiting.filter { $0.key.window != window }
    }

    private func follow() {
        guard watch == nil, mayLook else { return }
        watch = Task { @MainActor [weak self] in
            while let self, self.mayLook {
                try? await Task.sleep(for: Self.interval)
                self.look()
            }
            self?.watch = nil
        }
    }

    private var mayLook: Bool { waiting.keys.contains { mayBeUncovered($0.window) } }

    func sessionChanged(_ change: Int32) {
        switch change {
        case WTS_SESSION_LOCK: absence.isLocked = true
        case WTS_SESSION_UNLOCK: absence.isLocked = false
        case WTS_CONSOLE_DISCONNECT, WTS_REMOTE_DISCONNECT: absence.isDisconnected = true
        case WTS_CONSOLE_CONNECT, WTS_REMOTE_CONNECT: absence.isDisconnected = false
        default: return
        }
        lookSoon()
    }

    func displayChanged(isOff: Bool) {
        inputWatch?.cancel()
        inputWatch = nil
        absence.isDisplayOff = isOff
        guard isOff else { return lookSoon() }
        offSince = now()
        inputWatch = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.inputInterval)
                guard !Task.isCancelled, let self else { return }
                self.lookForInput()
            }
        }
    }

    func lookForInput() {
        guard absence.isDisplayOff, idleSeconds() + Self.inputGrace < now() - offSince else { return }
        QAEventLog.shared.write("display: used although told off, counts as on")
        displayChanged(isOff: false)
    }

    var isAway: Bool { QABackground.isOn ? askedAway : absence.isAway }

    var isOutOfReach: Bool { QABackground.isOn ? askedAway : WindowsSessionState.isOutOfReach() }

    func follow(_ owner: AnyObject, repeatedly repeats: Bool = false, changed: @escaping @MainActor () -> Void) {
        followers.add(owner, changed: changed)
        if repeats { repeatedly.add(owner, changed: changed) }
        if isAway { Task { @MainActor [weak owner] in if owner != nil { changed() } } }
    }

    private func tellSoon() {
        Task { @MainActor in self.tell() }
    }

    func tell() {
        let away = isAway
        guard away != isTold else { return }
        isTold = away
        QAEventLog.shared.write(away ? "windows: rest (\(QABackground.isOn ? "asked" : absence.reasons))" : "windows: go on")
        followers.tell()
        repeating?.cancel()
        repeating = away ? Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.repeatInterval)
                guard !Task.isCancelled, let self else { return }
                self.repeatedly.tell()
            }
        } : nil
        if !away { lookSoon() }
    }

#if DEBUG
    func followCheck() {
        guard QABackground.isOn, let file = ProcessInfo.processInfo.environment["YARDLET_AWAY_QA"] else { return }
        Task { @MainActor in
            while true {
                let last = (try? String(contentsOfFile: file, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).last
                if let last, last == "away" || last == "back", askedAway != (last == "away") {
                    askedAway = last == "away"
                    tell()
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
#endif

    static func isOpen(_ handle: UInt64) -> Bool {
        guard let window = HWND(bitPattern: UInt(handle)) else { return false }
        return !shared.isAway && IsWindowVisible(window) && !IsIconic(window)
    }

    static func isSeen(_ handle: UInt64) -> Bool {
        guard let window = HWND(bitPattern: UInt(handle)) else { return false }
        guard isOpen(handle) else { return false }
        if let front = GetForegroundWindow(), front == window { return true }
        guard !isCloaked(window), let frame = frame(of: window) else { return false }
        return !frame.uncovered(on: QABackground.isOn ? [frame] : screens(), by: covers(of: window)).isEmpty
    }

    private static func isCloaked(_ window: HWND) -> Bool {
        var cloaked: DWORD = 0
        let read = DwmGetWindowAttribute(window, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        return read >= 0 && cloaked != 0
    }

    private static func frame(of window: HWND) -> Area? {
        var rect = RECT()
        let read = DwmGetWindowAttribute(window, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &rect,
                                         DWORD(MemoryLayout<RECT>.size))
        guard read >= 0 || GetWindowRect(window, &rect) else { return nil }
        return Area(rect)
    }

    private static func screens() -> [Area] {
        var found: [Area] = []
        withUnsafeMutablePointer(to: &found) { list in
            _ = EnumDisplayMonitors(nil, nil, { _, _, rect, list in
                if let rect, let found = UnsafeMutablePointer<[Area]>(bitPattern: Int(list)) {
                    found.pointee.append(Area(rect.pointee))
                }
                return true
            }, LPARAM(Int(bitPattern: list)))
        }
        return found
    }

    private static func covers(of window: HWND) -> [Area] {
        var covers: [Area] = [], next = GetWindow(window, UINT(GW_HWNDPREV)), left = 4000
        while let above = next, left > 0 {
            left -= 1
            next = GetWindow(above, UINT(GW_HWNDPREV))
            guard IsWindowVisible(above), !IsIconic(above), hidesWhatIsBehind(above), !isCloaked(above),
                  let area = frame(of: above) else { continue }
            covers.append(area)
        }
        return covers
    }

    static func takesPointer(_ handle: UInt64) -> Bool {
        HWND(bitPattern: UInt(handle)).map { IsWindowEnabled($0) } == true && isOpen(handle)
    }

    static func isHeld(_ handle: UInt64) -> Bool {
        guard let window = HWND(bitPattern: UInt(handle)), IsWindow(window) else { return false }
        return !takesPointer(handle)
    }

    static func dropPlace(at place: CGPoint, own: UInt64, others: [WindowsDropWindows.Window]) -> WindowsDropWindows.Place {
        let point = POINT(x: LONG(place.x.rounded(.down)), y: LONG(place.y.rounded(.down)))
        let hit = WindowFromPoint(point).flatMap { GetAncestor($0, UINT(GA_ROOT)) }
        return WindowsDropWindows.place(at: place, own: own, others: others, shown: fromTheTop(),
                                        hit: hit.map { UInt64(UInt(bitPattern: $0)) })
    }

    private static func fromTheTop() -> some Sequence<WindowsDropWindows.Shown> {
        sequence(state: (next: GetTopWindow(nil), left: 4000)) { state in
            while let window = state.next, state.left > 0 {
                state = (GetWindow(window, UINT(GW_HWNDNEXT)), state.left - 1)
                guard IsWindowVisible(window), !IsIconic(window), !isCloaked(window), let area = frame(of: window) else { continue }
                return .init(handle: UInt64(UInt(bitPattern: window)), frame: area, hidesWhatIsBehind: hidesWhatIsBehind(window))
            }
            return nil
        }
    }

    private static func hidesWhatIsBehind(_ window: HWND) -> Bool {
        let style = DWORD(truncatingIfNeeded: GetWindowLongPtrW(window, GWL_EXSTYLE))
        if style & DWORD(WS_EX_TRANSPARENT) != 0 { return false }
        guard style & DWORD(WS_EX_LAYERED) != 0 else { return true }
        var alpha: BYTE = 0, flags: DWORD = 0
        guard GetLayeredWindowAttributes(window, nil, &alpha, &flags) else { return false }
        return flags & DWORD(LWA_COLORKEY) == 0 && (flags & DWORD(LWA_ALPHA) == 0 || alpha == 255)
    }

    struct Area: Equatable {
        static let smallest: Int32 = 16
        var left: Int32
        var top: Int32
        var right: Int32
        var bottom: Int32

        init(left: Int32, top: Int32, right: Int32, bottom: Int32) {
            (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
        }

        init(_ rect: RECT) {
            self.init(left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom)
        }

        private var isEmpty: Bool { left >= right || top >= bottom }
        private var isReadable: Bool { right - left >= Self.smallest && bottom - top >= Self.smallest }

        func contains(_ place: CGPoint) -> Bool {
            place.x >= Double(left) && place.x < Double(right) && place.y >= Double(top) && place.y < Double(bottom)
        }

        private func common(with other: Area) -> Area {
            Area(left: max(left, other.left), top: max(top, other.top),
                 right: min(right, other.right), bottom: min(bottom, other.bottom))
        }

        private func without(_ other: Area) -> [Area] {
            let common = common(with: other)
            guard !common.isEmpty else { return [self] }
            return [Area(left: left, top: top, right: right, bottom: common.top),
                    Area(left: left, top: common.bottom, right: right, bottom: bottom),
                    Area(left: left, top: common.top, right: common.left, bottom: common.bottom),
                    Area(left: common.right, top: common.top, right: right, bottom: common.bottom)].filter { !$0.isEmpty }
        }

        func uncovered(on screens: [Area], by covers: [Area]) -> [Area] {
            var left = screens.map(common).filter(\.isReadable)
            for cover in covers where !left.isEmpty {
                left = left.flatMap { $0.without(cover) }.filter(\.isReadable)
            }
            return left
        }
    }
}
