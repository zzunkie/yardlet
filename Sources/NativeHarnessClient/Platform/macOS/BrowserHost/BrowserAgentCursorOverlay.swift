import AppKit
import QuartzCore

@MainActor
final class BrowserAgentCursorOverlay {
    let layer = CALayer()
    private let pointer = CAShapeLayer()
    private let ripple = CAShapeLayer()
    private let badge = CALayer()
    private let label = CATextLayer()
    private var spot: CGPoint?
    private var hiding: Task<Void, Never>?
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var lingers: Duration = .milliseconds(1_600)

    static let pointerSize = CGSize(width: 16, height: 22)

    init() {
        let still: [String: any CAAction] = [
            "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "contents": NSNull(),
            "string": NSNull(), "backgroundColor": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
            "transform": NSNull(), "path": NSNull(), "sublayers": NSNull(), "contentsScale": NSNull()
        ]
        for part in [layer, pointer, ripple, badge, label] as [CALayer] { part.actions = still }
        layer.isHidden = true
        layer.zPosition = 10
        layer.anchorPoint = .zero

        ripple.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        ripple.path = CGPath(ellipseIn: ripple.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        ripple.fillColor = nil
        ripple.lineWidth = 2
        ripple.opacity = 0
        layer.addSublayer(ripple)

        pointer.bounds = CGRect(origin: .zero, size: Self.pointerSize)
        pointer.anchorPoint = .zero
        pointer.path = Self.arrow()
        pointer.lineWidth = 1.5
        pointer.lineJoin = .round
        pointer.strokeColor = NSColor.white.cgColor
        pointer.shadowColor = NSColor.black.cgColor
        pointer.shadowOpacity = 0.3
        pointer.shadowRadius = 2
        pointer.shadowOffset = CGSize(width: 0, height: 1)
        pointer.isHidden = true
        layer.addSublayer(pointer)

        badge.anchorPoint = .zero
        badge.cornerRadius = 9
        badge.masksToBounds = false
        badge.shadowColor = NSColor.black.cgColor
        badge.shadowOpacity = 0.22
        badge.shadowRadius = 4
        badge.shadowOffset = CGSize(width: 0, height: 1)
        label.anchorPoint = .zero
        label.alignmentMode = .center
        label.truncationMode = .end
        badge.addSublayer(label)
        layer.addSublayer(badge)
    }

    var isShown: Bool { !layer.isHidden }

    static func text(for action: BrowserAgentCue.Action) -> String {
        switch action {
        case .click: L10n.string("Clicking…")
        case .type: L10n.string("Typing…")
        case .key: L10n.string("Pressing a key…")
        case .scroll: L10n.string("Scrolling…")
        case .navigate: L10n.string("Opening a page…")
        case .select: L10n.string("Choosing an option…")
        case .upload: L10n.string("Choosing a file…")
        case .fill: L10n.string("Filling in…")
        }
    }

    func show(_ action: BrowserAgentCue.Action, at point: CGPoint?, in bounds: CGRect, appearance: NSAppearance,
              scale: CGFloat) {
        hiding?.cancel()
        let still = reducesMotion()
        var accent = NSColor.controlAccentColor.cgColor
        appearance.performAsCurrentDrawingAppearance { accent = NSColor.controlAccentColor.cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        layer.removeAnimation(forKey: "fade")
        let wasHidden = layer.isHidden
        layer.isHidden = false
        layer.opacity = 1
        pointer.fillColor = accent
        ripple.strokeColor = accent
        badge.backgroundColor = accent
        for part in [pointer, ripple, badge, label] as [CALayer] { part.contentsScale = scale }
        let target = point.map { CGPoint(x: min(max($0.x, bounds.minX), bounds.maxX), y: min(max($0.y, bounds.minY), bounds.maxY)) }
        if let target {
            let from = spot ?? target
            pointer.isHidden = false
            pointer.position = target
            if !still, !wasHidden || spot != nil, from != target {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(point: pointer.presentation()?.position ?? from)
                move.toValue = NSValue(point: target)
                move.duration = 0.32
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pointer.add(move, forKey: "move")
            }
            spot = target
            if action == .click { pulse(at: target, still: still, delay: still || from == target ? 0 : 0.28) }
        }
        place(Self.text(for: action), near: spot, in: bounds, still: still || !wasHidden)
        if wasHidden, !still { fadeIn() }
        CATransaction.commit()
        hiding = Task { [weak self, lingers] in
            try? await Task.sleep(for: lingers)
            guard !Task.isCancelled else { return }
            self?.fadeOut(duration: 0.3)
        }
    }

    func yield() {
        guard isShown else { return }
        hiding?.cancel()
        hiding = nil
        fadeOut(duration: 0.12)
    }

    func hide() {
        hiding?.cancel()
        hiding = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in [layer, pointer, ripple, badge] as [CALayer] { part.removeAllAnimations() }
        layer.isHidden = true
        ripple.opacity = 0
        spot = nil
        pointer.isHidden = true
        CATransaction.commit()
    }

    private func place(_ text: String, near point: CGPoint?, in bounds: CGRect, still: Bool) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let measured = attributed.size()
        let size = CGSize(width: min(ceil(measured.width) + 20, max(40, bounds.width - 16)), height: 20)
        label.string = attributed
        label.frame = CGRect(x: 10, y: (size.height - ceil(measured.height)) / 2, width: size.width - 20,
                             height: ceil(measured.height))
        var origin: CGPoint
        if let point {
            origin = CGPoint(x: point.x + Self.pointerSize.width - 2, y: point.y + Self.pointerSize.height - 4)
            if origin.x + size.width > bounds.maxX - 8 { origin.x = point.x - size.width - 4 }
            if origin.y + size.height > bounds.maxY - 8 { origin.y = point.y - size.height - 4 }
        } else {
            origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY + 12)
        }
        origin.x = min(max(origin.x, bounds.minX + 8), max(bounds.minX + 8, bounds.maxX - size.width - 8))
        origin.y = min(max(origin.y, bounds.minY + 8), max(bounds.minY + 8, bounds.maxY - size.height - 8))
        let previous = badge.presentation()?.frame ?? badge.frame
        badge.frame = CGRect(origin: origin, size: size)
        guard !still, previous.width > 0, previous.origin != origin else { return }
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: previous.origin)
        move.toValue = NSValue(point: origin)
        move.duration = 0.32
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        badge.add(move, forKey: "move")
    }

    private func pulse(at point: CGPoint, still: Bool, delay: CFTimeInterval) {
        ripple.position = point
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.duration = still ? 0.4 : 0.5
        group.beginTime = CACurrentMediaTime() + delay
        group.fillMode = .backwards
        if still {
            group.animations = [fade]
        } else {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.3
            grow.toValue = 1.4
            group.animations = [fade, grow]
        }
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ripple.opacity = 0
        ripple.add(group, forKey: "pulse")
    }

    private func fadeIn() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.15
        layer.add(fade, forKey: "fade")
    }

    private func fadeOut(duration: CFTimeInterval) {
        guard isShown else { return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.layer.opacity == 0 else { return }
                self.hide()
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = 0
        fade.duration = reducesMotion() ? min(duration, 0.15) : duration
        layer.opacity = 0
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    private static func arrow() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 1, y: 18))
        path.addLine(to: CGPoint(x: 5.5, y: 14))
        path.addLine(to: CGPoint(x: 8.5, y: 20.5))
        path.addLine(to: CGPoint(x: 11.5, y: 19.2))
        path.addLine(to: CGPoint(x: 8.6, y: 12.8))
        path.addLine(to: CGPoint(x: 14.5, y: 12.8))
        path.closeSubpath()
        return path
    }
}
