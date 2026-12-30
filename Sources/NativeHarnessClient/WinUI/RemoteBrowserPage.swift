import Foundation
import Observation
import UWP
import WindowsFoundation
import WinSDK
import WinUI
import YardletRemote

@MainActor
final class RemoteBrowserPage {
    private struct Drag {
        var x: Double
        var y: Double
        var isMoving = false
        var movedAt = ContinuousClock.now
    }

    private static let wheelNotch = 100.0
    private static let moveRest: Duration = .milliseconds(50)
    private static let drawLimit: Duration = .milliseconds(500)
    private static let dragStart = 3.0
    private static let leastPart = 0.7

    let view = Grid()
    var windowHandle: @MainActor () -> UInt64 = { 0 }
    var heightWithoutBars: @MainActor () -> Double = { 0 }
    var onPicture: @MainActor (Bool) -> Void = { _ in }
    var onNewPicture: @MainActor () -> Void = {}
    private(set) var hasKeyboard = false
    private let browser: RemoteBrowserModel
    private let log: QAEventLog
    private let stage = Grid()
    private var pictures = [Image(), Image()]
    private var sizes: [ObjectIdentifier: (width: Double, height: Double)] = [:]
    private let input = TextBox()
    private let secret = PasswordBox()
    private let composing = Border()
    private let composingText = ConversationStyle.text("", size: ConversationStyle.bodySize)
    private var typing = TerminalTyping()
    private var clicks = RemotePageClicks()
    private var drag: Drag?
    private var spot = (x: 12.0, y: 12.0)
    private var tab: String?
    private var latest: RemoteBrowserModel.Frame?
    private var waiting: RemoteBrowserModel.Frame?
    private var drawing: Int?
    private let shrunk = RemoteShrunkPages()
    private var draws = 0
    private var shown: (width: Double, height: Double)?
    private var sheet = RemotePageSheet()
    private var decoding: RemoteBrowserModel.Frame?
    private var drawnFrame: RemoteBrowserModel.Frame?
    private var reads = 0
    private var isStopped = false
    private var rootScale: Double?

    init(browser: RemoteBrowserModel, log: QAEventLog) {
        self.browser = browser
        self.log = log
        view.background = WindowsTheme.subtleFill.brush
        for picture in pictures {
            picture.stretch = .fill
            picture.horizontalAlignment = .left
            picture.verticalAlignment = .top
            let id = ObjectIdentifier(picture)
            picture.imageOpened.addHandler { [weak self] _, _ in
                guard let self, self.pictures.first.map(ObjectIdentifier.init) == id, let drawing = self.drawing else { return }
                self.drawn(drawing, isOpen: true)
            }
            stage.children.append(picture)
        }
        view.children.append(stage)
        makeInput()
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.loaded.addHandler { [weak self] _, _ in
            self?.followRoot()
            self?.fit()
        }
        handlePointer()
    }

    func start() {
        follow()
        followScale()
#if DEBUG
        followCheck()
#endif
    }

    func stop() {
        isStopped = true
        reads += 1
        show(nil)
        clearTyping()
    }

    func describe(_ name: String) {
        try? AutomationProperties.setName(view, name)
        for field in [input, secret] as [WinUI.Control] { try? AutomationProperties.setName(field, name) }
    }

    func focus(by state: FocusState = .programmatic) {
        _ = try? (isSecret ? secret : input as WinUI.Control).focus(state)
    }

    var isSecret = false {
        didSet { if isSecret != oldValue, hasKeyboard { focus() } }
    }

    var isHeld = false {
        didSet { if isHeld, !oldValue { clearTyping() } }
    }

    private func follow() {
        guard !isStopped else { return }
        reads += 1
        let read = reads
        let (frame, tab) = withObservationTracking {
            (browser.frame ?? browser.standIn, "\(browser.taskID ?? "") \(browser.tabID ?? "")")
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        if tab != self.tab {
            if self.tab != nil { clearTyping() }
            self.tab = tab
            sheet = RemotePageSheet()
        }
        show(frame)
    }

    private func followScale() {
        guard !isStopped else { return }
        _ = withObservationTracking { InterfaceScale.shared.value } onChange: { [weak self] in
            Task { @MainActor in self?.followScale() }
        }
        fit()
    }

    private func followRoot() {
        guard rootScale == nil, let root = view.xamlRoot else { return }
        rootScale = root.rasterizationScale
        root.changed.addHandler { [weak self] root, _ in
            guard let self, !self.isStopped, let root else { return }
            if root.rasterizationScale != self.rootScale {
                self.rootScale = root.rasterizationScale
                self.fit()
            }
            self.drawNext()
        }
    }
}

extension RemoteBrowserPage {
    private func show(_ frame: RemoteBrowserModel.Frame?) {
        guard frame != latest else { return }
        let had = latest != nil
        latest = frame
        waiting = frame
        if frame == nil {
            drawing = nil
            shrunk.forget()
            shown = nil
            sheet = RemotePageSheet()
            decoding = nil
            drawnFrame = nil
            sizes = [:]
            for picture in pictures { picture.source = nil }
            clearTyping()
        }
        if had != (frame != nil) { onPicture(frame != nil) }
        if frame != nil { onNewPicture() }
        drawNext()
    }

    private func drawNext() {
        guard !isStopped, drawing == nil, let frame = waiting, view.xamlRoot?.isHostVisible != false else { return }
        waiting = nil
        draws += 1
        let draw = draws
        drawing = draw
        guard shrunk.hasPage, browser.isAgentsPage || RemoteShrunkPages.isExpected(from: browser.hostVersion) else {
            return self.draw(frame, as: draw)
        }
        Task { [weak self, shrunk] in
            let verdict = await shrunk.verdict(on: frame)
            guard let self, draw == self.drawing else { return }
            switch verdict {
            case .draw: self.draw(frame, as: draw)
            case .hold: self.hold(frame)
            case .ask:
                self.browser.askForAnotherPicture()
                self.hold(frame)
            }
        }
    }

    private func hold(_ frame: RemoteBrowserModel.Frame) {
        log.write("host page: held a shrunk picture")
        drawing = nil
        guard waiting == nil else { return drawNext() }
        let draw = draws, rest = shrunk.rest()
        Task { [weak self] in
            try? await Task.sleep(for: rest)
            guard let self, draw == self.draws, self.latest == frame else { return }
            self.waiting = frame
            self.drawNext()
        }
    }

    private func draw(_ frame: RemoteBrowserModel.Frame, as draw: Int) {
        guard let picture = pictures.first else { return }
        shrunk.shown(frame)
        decoding = frame
        let bitmap = BitmapImage()
        let size = (width: frame.viewportWidth, height: frame.viewportHeight)
        sizes[ObjectIdentifier(picture)] = size
        sheet.take(size, area: area)
        place(picture)
        picture.source = bitmap
        Task { [weak self] in
            if await PackagedImage.read(frame.image, into: bitmap) { try? await Task.sleep(for: Self.drawLimit) }
            self?.drawn(draw, isOpen: false)
        }
    }

    private func drawn(_ draw: Int, isOpen: Bool) {
        guard draw == drawing else { return }
        drawing = nil
        guard let picture = pictures.first, let size = sizes[ObjectIdentifier(picture)] else { return }
        pictures.reverse()
        try? stage.children.move(0, 1)
        if shown.map({ $0 != size }) ?? true {
            log.write("host page: \(Int(saturating: size.width)) x \(Int(saturating: size.height))")
            if isOpen, sheet.size(for: size, area: area) == size { pictures.first?.source = nil }
        }
        shown = size
        drawnFrame = decoding
        if let decoding { browser.drew(decoding) }
        drawNext()
    }

    private func place(_ picture: Image) {
        guard let size = sizes[ObjectIdentifier(picture)], let fit = fit(of: size) else { return }
        picture.margin = Thickness(left: fit.left, top: 0, right: 0, bottom: 0)
        picture.width = fit.width
        picture.height = fit.height
    }

    private func fit(of size: (width: Double, height: Double)) -> RemotePageFit? {
        RemotePageFit(width: size.width, height: size.height, area: area, sheet: sheet)
    }

    private var area: (width: Double, height: Double) { (view.actualWidth, view.actualHeight) }

    func fit() {
        guard !isStopped, view.actualWidth > 0, view.actualHeight > 0, let root = view.xamlRoot else { return }
        for picture in pictures { place(picture) }
        let scale = InterfaceScale.shared.value, whole = heightWithoutBars()
        let height = view.actualHeight < whole * Self.leastPart ? view.actualHeight : max(view.actualHeight, whole)
        browser.setPanelSize(width: view.actualWidth * scale, height: height * scale,
                             scale: Double(root.rasterizationScale))
    }
}

extension RemoteBrowserPage {
    private func handlePointer() {
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.view) else { return }
            self.focus(by: .pointer)
            guard point.properties?.isLeftButtonPressed == true else { return }
            args.handled = true
            _ = try? self.view.capturePointer(args.pointer)
            self.pressed(at: Double(point.position.x), Double(point.position.y))
        }
        view.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args, self.drag != nil, let point = try? args.getCurrentPoint(self.view) else { return }
            self.dragged(to: Double(point.position.x), Double(point.position.y))
            args.handled = true
        }
        view.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.view) else { return }
            self.released(at: Double(point.position.x), Double(point.position.y))
            _ = try? self.view.releasePointerCapture(args.pointer)
        }
        view.pointerCaptureLost.addHandler { [weak self] _, _ in
            guard let self, let drag = self.drag else { return }
            self.released(at: drag.x, drag.y)
        }
        view.pointerWheelChanged.addHandler { [weak self] _, args in
            guard let self, let args, !TaskKeys.isControlDown, let point = try? args.getCurrentPoint(self.view),
                  let properties = point.properties else { return }
            args.handled = true
            self.wheelTurned(Double(properties.mouseWheelDelta) / 120 * Self.wheelNotch,
                             isSideways: properties.isHorizontalMouseWheel, at: Double(point.position.x), Double(point.position.y))
        }
    }

    private func pagePoint(_ x: Double, _ y: Double) -> (x: Double, y: Double)? {
        guard browser.takesInput(on: drawnFrame), let shown, let fit = fit(of: shown),
              let point = fit.point(x: x, y: y) else { return nil }
        return browser.pagePoint(x: point.x, y: point.y, drawnWidth: fit.width, pageWidth: shown.width)
    }

    private func moveSpot(to point: (x: Double, y: Double)) {
        spot = point
        for field in [input, secret] as [FrameworkElement] {
            field.margin = Thickness(left: point.x, top: point.y, right: 0, bottom: 0)
        }
    }

    private static var modifiers: [String]? {
        let names = [TaskKeys.isShiftDown ? "shift" : nil, TaskKeys.isAltDown ? "alt" : nil,
                     TaskKeys.isControlDown ? "meta" : nil].compactMap { $0 }
        return names.isEmpty ? nil : names
    }

    private func pressed(at x: Double, _ y: Double) {
        finishTyping()
        moveSpot(to: (x, y))
        drag = Drag(x: x, y: y)
    }

    private func dragged(to x: Double, _ y: Double) {
        guard var drag, let page = pagePoint(x, y) else { return }
        if !drag.isMoving {
            guard hypot(x - drag.x, y - drag.y) > Self.dragStart, let from = pagePoint(drag.x, drag.y) else { return }
            drag.isMoving = true
            browser.input(RemoteTabInput(kind: .mouse, x: from.x, y: from.y, action: "down", modifiers: Self.modifiers))
        } else if ContinuousClock.now - drag.movedAt < Self.moveRest {
            return
        }
        drag.movedAt = .now
        drag.x = x
        drag.y = y
        self.drag = drag
        browser.input(RemoteTabInput(kind: .mouse, x: page.x, y: page.y, button: "left", action: "move"))
    }

    private func released(at x: Double, _ y: Double) {
        guard let drag else { return }
        self.drag = nil
        if drag.isMoving {
            guard let page = pagePoint(x, y) ?? pagePoint(drag.x, drag.y) else { return }
            browser.input(RemoteTabInput(kind: .mouse, x: page.x, y: page.y, action: "up"))
        } else if let page = pagePoint(x, y) {
            let count = clicks.count(x: x, y: y, within: .milliseconds(Int(GetDoubleClickTime())))
            browser.input(.click(x: page.x, y: page.y, clickCount: count > 1 ? count : nil, modifiers: Self.modifiers))
        }
    }

    private func wheelTurned(_ distance: Double, isSideways: Bool, at x: Double, _ y: Double) {
        guard let shown, let fit = fit(of: shown), let page = pagePoint(x, y),
              let factor = browser.pagePoint(x: 1, y: 1, drawnWidth: fit.width, pageWidth: shown.width)?.x else { return }
        if isSideways {
            browser.scroll(x: page.x, y: page.y, deltaX: distance * factor, deltaY: 0)
        } else if TaskKeys.isShiftDown {
            browser.scroll(x: page.x, y: page.y, deltaX: -distance * factor, deltaY: 0)
        } else {
            browser.scroll(x: page.x, y: page.y, deltaX: 0, deltaY: -distance * factor)
        }
    }
}

extension RemoteBrowserPage {
    private func makeInput() {
        for field in [input, secret] as [WinUI.Control] {
            field.width = 320
            field.minWidth = 0
            field.minHeight = 0
            field.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            field.horizontalAlignment = .left
            field.verticalAlignment = .top
            field.opacity = 0
            field.isHitTestVisible = false
            HeldKeys.repeats(in: field, as: .terminal)
            field.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
            field.lostFocus.addHandler { [weak self] _, _ in
                self?.hasKeyboard = false
                self?.finishTyping()
            }
            view.children.append(field)
        }
        input.isSpellCheckEnabled = false
        input.isTextPredictionEnabled = false
        input.contextFlyout = nil
        moveSpot(to: spot)
        input.textCompositionStarted.addHandler { [weak self] _, args in
            guard let args else { return }
            self?.composed(at: args.startIndex, count: args.length)
        }
        input.textCompositionChanged.addHandler { [weak self] _, args in
            guard let args else { return }
            self?.composed(at: args.startIndex, count: args.length)
        }
        input.textCompositionEnded.addHandler { [weak self] _, _ in
            self?.typing.endComposition()
            self?.sendTyped()
        }
        input.textChanged.addHandler { [weak self] _, _ in self?.sendTyped() }
        secret.passwordChanged.addHandler { [weak self] _, _ in
            guard let self, !self.secret.password.isEmpty else { return }
            let words = self.secret.password
            self.secret.password = ""
            self.send(words)
        }
        composing.child = composingText
        composing.padding = Thickness(left: 4, top: 1, right: 4, bottom: 2)
        composing.cornerRadius = ComposerParts.corners(4)
        composing.background = WindowsTheme.elevated.brush
        composing.borderBrush = WindowsTheme.strongSeparator.brush
        composing.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        composing.horizontalAlignment = .left
        composing.verticalAlignment = .top
        composing.isHitTestVisible = false
        composing.visibility = .collapsed
        view.children.append(composing)
    }

    func take(_ press: TerminalKeys.Press, isHeld repeats: Bool = false) -> Bool {
        guard hasKeyboard, !typing.keeps(press),
              let action = RemotePageKeys.action(for: press, inField: browser.watchedTab?.editableField == true) else { return false }
        finishTyping()
        switch action {
        case .copy: browser.copy()
        case .cut where isHeld, .paste where isHeld, .press where isHeld: browser.noteHeldKey()
        case .cut: browser.copy(cut: true)
        case .paste:
            guard let text = WindowsClipboard.text(window: windowHandle()) else { break }
            send(text.replacingOccurrences(of: "\r\n", with: "\n"))
        case .press where repeats && browser.keysPileUp: break
        case let .press(key): browser.input(.key(key))
        }
        return true
    }

    private func composed(at start: Int32, count: Int32) {
        typing.compose(at: Int(start), count: Int(count))
        sendTyped()
    }

    private func sendTyped() {
        send(typing.take(from: input.text))
        let words = typing.composing(in: input.text)
        composingText.text = words
        composing.visibility = words.isEmpty ? .collapsed : .visible
        var left = spot.x
        if !words.isEmpty {
            try? composing.measure(Size(width: .infinity, height: .infinity))
            left = min(left, max(0, view.actualWidth - Double(composing.desiredSize.width) + composing.margin.left))
        }
        composing.margin = Thickness(left: left, top: spot.y + 12, right: 0, bottom: 0)
        guard typing.composition == nil, !input.text.isEmpty else { return }
        Task { [weak self] in
            guard let self, self.typing.composition == nil, !self.input.text.isEmpty else { return }
            self.send(self.typing.take(from: self.input.text))
            self.input.text = ""
            self.typing.reset()
        }
    }

    private func finishTyping() {
        guard !input.text.isEmpty else { return }
        typing.endComposition()
        sendTyped()
    }

    private func clearTyping() {
        typing.reset()
        composing.visibility = .collapsed
        input.text = ""
        secret.password = ""
    }

    private func send(_ words: String) {
        guard !words.isEmpty else { return }
        browser.input(.text(String(words.prefix(RemoteProtocol.maxTabInputCharacters))))
    }
}

#if DEBUG
extension RemoteBrowserPage {
    private func followCheck() {
        guard QABackground.isOn, let path = ProcessInfo.processInfo.environment["YARDLET_HOST_PAGE_QA"] else { return }
        let lines = { (try? String(contentsOfFile: path, encoding: .utf8))?.split(whereSeparator: \.isNewline).map(String.init) ?? [] }
        var done = lines().count
        Task { [weak self] in
            while let self, !self.isStopped {
                let all = lines()
                for line in all.dropFirst(done) { await self.act(line) }
                done = max(done, all.count)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func act(_ line: String) async {
        let words = line.split(separator: " ")
        let numbers = words.dropFirst().compactMap { Double($0) }
        guard words.first != "count" else { return log.write("host page pictures: \(draws)") }
        guard let shown, let fit = fit(of: shown), numbers.count >= 2 else { return log.write("host page: no \(line)") }
        let place = { (x: Double, y: Double) in (x: fit.left + x * fit.width, y: y * fit.height) }
        let from = place(numbers[0], numbers[1])
        switch words.first {
        case "click":
            focus()
            for _ in 0..<(numbers.count > 2 ? Int(numbers[2]) : 1) {
                pressed(at: from.x, from.y)
                released(at: from.x, from.y)
            }
        case "drag" where numbers.count == 4:
            let end = place(numbers[2], numbers[3])
            pressed(at: from.x, from.y)
            for step in 1...6 {
                dragged(to: from.x + (end.x - from.x) * Double(step) / 6, from.y + (end.y - from.y) * Double(step) / 6)
                try? await Task.sleep(for: .milliseconds(70))
            }
            released(at: end.x, end.y)
        case "wheel" where numbers.count == 3:
            wheelTurned(numbers[2] * Self.wheelNotch, isSideways: false, at: from.x, from.y)
        default:
            return log.write("host page: no \(line)")
        }
        log.write("host page: did \(line)")
    }
}
#endif
