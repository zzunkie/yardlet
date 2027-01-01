import AppKit
import SwiftUI

struct DesignSpinner: View {
    var size: CGFloat = DesignProgressMetrics.spinner
    var label = L10n.string("In progress")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DesignSpinnerLayer(turns: !reduceMotion)
            .frame(width: size, height: size)
            .accessibilityRepresentation { ProgressView(label) }
    }
}

private struct DesignSpinnerLayer: NSViewRepresentable {
    let turns: Bool

    func makeNSView(context: Context) -> DesignSpinnerView { DesignSpinnerView() }

    func updateNSView(_ view: DesignSpinnerView, context: Context) {
        view.show(track: ParityTheme.strongSeparator.resolve(in: context.environment).cgColor,
                  arc: ParityTheme.text2.resolve(in: context.environment).cgColor, turns: turns)
    }
}

final class DesignSpinnerView: NSView {
    private static let turnKey = "Yardlet.turn"
    private static let lineWidth: CGFloat = DesignProgressMetrics.spinnerLine
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private var turns = false

    var isTurning: Bool { arc.animation(forKey: Self.turnKey) != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for shape in [track, arc] {
            shape.fillColor = nil
            shape.lineWidth = Self.lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(track trackColor: CGColor, arc arcColor: CGColor, turns: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.strokeColor = trackColor
        arc.strokeColor = arcColor
        CATransaction.commit()
        self.turns = turns
        updateTurning()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let center = CGPoint(x: bounds.midX, y: bounds.midY), radius = min(bounds.width, bounds.height) / 2
        for shape in [track, arc] { shape.frame = bounds }
        track.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2),
                            transform: nil)
        let path = CGMutablePath()
        path.addArc(center: center, radius: radius, startAngle: 0, endAngle: -DesignProgressMetrics.arcShare * 2 * .pi,
                    clockwise: true)
        arc.path = path
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTurning()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        for shape in [track, arc] { shape.contentsScale = window?.backingScaleFactor ?? 2 }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func updateTurning() {
        guard turns, window != nil else { return arc.removeAnimation(forKey: Self.turnKey) }
        guard !isTurning else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = DesignProgressMetrics.turn
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: Self.turnKey)
    }
}

private enum DesignAmount {
    static func share(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
    static func color(_ share: Double) -> Color {
        share >= DesignProgressMetrics.warningShare ? ParityTheme.statusWarning : ParityTheme.accent
    }
}

struct DesignMeter: View {
    let label: String
    let value: Double
    var warns = false

    var body: some View {
        let share = DesignAmount.share(value)
        GeometryReader { box in
            Capsule().fill(ParityTheme.selectedFill)
            if share > 0 {
                Capsule().fill(warns ? ParityTheme.statusWarning : ParityTheme.accent)
                    .frame(width: max(DesignProgressMetrics.meter, box.size.width * share))
            }
        }
        .frame(height: DesignProgressMetrics.meter)
        .accessibilityRepresentation { ProgressView(label, value: share) }
    }
}

struct DesignRing: View {
    let label: String
    let value: Double

    var body: some View {
        let share = DesignAmount.share(value)
        Circle().stroke(ParityTheme.strongSeparator, lineWidth: DesignProgressMetrics.ringLine)
            .overlay {
                Circle().trim(from: 0, to: share)
                    .stroke(DesignAmount.color(share), style: StrokeStyle(lineWidth: DesignProgressMetrics.ringLine, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: DesignProgressMetrics.ring, height: DesignProgressMetrics.ring)
            .accessibilityRepresentation { ProgressView(label, value: share) }
    }
}
