import Foundation
@preconcurrency import WindowsFoundation
import WinUI

struct WebPageCoverRule: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case none
        case laying
        case laid(ContinuousClock.Instant)
        case settling(ContinuousClock.Instant)
    }

    enum Step: Equatable, Sendable {
        case go
        case lay
        case wait
    }

    static let longest: Duration = .seconds(1)
    static let layingLimit: Duration = .milliseconds(150)
    static let fresh: Duration = .milliseconds(400)

    private(set) var state = State.none
    private(set) var pictures = 0
    private(set) var isHeld = false
    private(set) var turn = 0

    enum Layout: Equatable, Sendable {
        case hold
        case release
        case other
    }

    static func layout(_ method: String, isHeld: Bool, holdsLayout: Bool) -> Layout {
        switch method {
        case "Emulation.setDeviceMetricsOverride": holdsLayout ? .hold : isHeld ? .release : .other
        case "Emulation.clearDeviceMetricsOverride": isHeld ? .release : .other
        default: .other
        }
    }

    static func changesSize(_ params: String, isPlain: Bool) -> Bool {
        guard isPlain else { return true }
        guard let asked = try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)) else { return false }
        return asked["clip"]?["width"] != nil || asked["captureBeyondViewport"]?.boolValue == true
    }

    mutating func next(at now: ContinuousClock.Instant) -> Step {
        switch state {
        case .laying: return .wait
        case .laid: return .go
        case .settling(let since):
            guard now - since < Self.fresh else { return .wait }
            state = .laid(since)
            return .go
        case .none:
            guard pictures == 0, !isHeld else { return .go }
            state = .laying
            turn += 1
            return .lay
        }
    }

    mutating func began(holding: Bool) {
        if holding { isHeld = true } else { pictures += 1 }
    }

    mutating func laid(_ laying: Int, at now: ContinuousClock.Instant) -> Bool {
        guard state == .laying, turn == laying else { return false }
        state = .laid(now)
        return true
    }

    mutating func ended(holding: Bool) -> Bool {
        if holding { isHeld = false } else { pictures = max(0, pictures - 1) }
        guard pictures == 0, !isHeld, case .laid(let since) = state else { return false }
        state = .settling(since)
        return true
    }

    func isSettling(_ laying: Int) -> Bool {
        guard case .settling = state else { return false }
        return turn == laying
    }

    mutating func lifted() { state = .none }
}

struct WebPageHiddenText: Equatable, Sendable {
    private(set) var frames = 0
    var isAny: Bool { frames > 0 }

    static func hides(_ params: String) -> Bool {
        params.contains("window.__yardletKeyCover ||=") || params.contains("window.__yardletPickHidden = hidden")
    }

    static func shows(_ params: String) -> Bool {
        params.contains("window.__yardletKeyCover?.release()") || params.contains("delete window.__yardletPickHidden")
    }

    mutating func hid(_ answer: String) {
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8))
        if (value?["result"]?["value"]?.integerValue ?? 0) > 0 { frames += 1 }
    }

    mutating func showed() { frames = max(0, frames - 1) }
}

@MainActor
final class WebPageCover {
    private static let twoFrames: Duration = .milliseconds(34)

    private var rule = WebPageCoverRule()
    private var image: Image?
    private var holder: WinUI.Panel?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var settles = 0
    var isHeld: Bool { rule.isHeld }

    func begin(holding: Bool, over panel: @MainActor () -> WinUI.Panel?, still: @escaping @MainActor () async -> Data?) async {
        waits: while let panel = panel() {
            switch rule.next(at: .now) {
            case .go: break waits
            case .wait: await change()
            case .lay:
                lay(over: panel, still)
                await change()
                break waits
            }
        }
        rule.began(holding: holding)
    }

    func end(holding: Bool, settled: @escaping @MainActor () async -> Void) {
        guard rule.ended(holding: holding) else { return }
        settles += 1
        let turn = rule.turn, settle = settles
        Task { [weak self] in
            await settled()
            try? await Task.sleep(for: Self.twoFrames)
            guard let self, self.settles == settle, self.rule.isSettling(turn) else { return }
            self.lift()
        }
    }

    func lift() {
        rule.lifted()
        if let image, let holder {
            var index: UInt32 = 0
            if holder.children.indexOf(image, &index) { holder.children.removeAt(index) }
            image.source = nil
        }
        image = nil
        holder = nil
        tellChange()
    }

    private func change() async {
        await withCheckedContinuation { waiting.append($0) }
    }

    private func tellChange() {
        let told = waiting
        waiting = []
        told.forEach { $0.resume() }
    }

    private func lay(over panel: WinUI.Panel, _ still: @escaping @MainActor () async -> Data?) {
        let turn = rule.turn, started = ContinuousClock.now
        Task { [weak self] in
            guard let picture = await still(), let self, self.isLaying(turn) else { return self?.giveUp(turn) ?? () }
            let image = Image(), bitmap = BitmapImage()
            image.stretch = .fill
            image.isHitTestVisible = false
            try? AutomationProperties.setAccessibilityView(image, .raw)
            image.imageOpened.addHandler { [weak self] _, _ in self?.opened(turn, since: started) }
            image.source = bitmap
            panel.children.append(image)
            self.image = image
            self.holder = panel
            if await !PackagedImage.read(picture, into: bitmap) { self.giveUp(turn) }
        }
        Task { [weak self] in
            try? await Task.sleep(for: WebPageCoverRule.layingLimit)
            self?.giveUp(turn)
        }
    }

    private func opened(_ turn: Int, since started: ContinuousClock.Instant) {
        Task { [weak self] in
            try? await Task.sleep(for: Self.twoFrames)
            guard let self, self.rule.laid(turn, at: .now) else { return }
            let took = (ContinuousClock.now - started) / .milliseconds(1)
            QAEventLog.shared.write("browser: page covered for a picture after \(Int(took)) ms")
            self.tellChange()
            try? await Task.sleep(for: WebPageCoverRule.longest)
            guard self.rule.turn == turn, self.rule.state != .none else { return }
            QAEventLog.shared.write("browser: cover taken away at its limit")
            self.lift()
        }
    }

    private func isLaying(_ turn: Int) -> Bool { rule.turn == turn && rule.state == .laying }

    private func giveUp(_ turn: Int) {
        guard isLaying(turn) else { return }
        QAEventLog.shared.write("browser: page not covered for a picture")
        lift()
    }
}
